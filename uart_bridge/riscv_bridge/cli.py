"""Command-line API for native callers; progress goes to stderr, JSON to stdout."""
import argparse
import importlib.util
import json
import os
import sys
from dataclasses import replace
from pathlib import Path

from . import BASE
from .config import DEFAULT_SETTINGS_PATH, load_settings
from .handoff import apply_inputs, publish_handoff, ensure_output_directory


def number(text):
    return int(text, 0)


def log(message):
    print(message, file=sys.stderr, flush=True)


def interactive_input():
    if not sys.stdin.isatty():
        return False
    if os.name == 'nt':
        # Windows reports NUL as a tty too; only a real console can answer a prompt.
        import ctypes
        import msvcrt
        mode = ctypes.c_ulong()
        try:
            handle = msvcrt.get_osfhandle(sys.stdin.fileno())
            return bool(ctypes.windll.kernel32.GetConsoleMode(ctypes.c_void_p(handle),ctypes.byref(mode)))
        except (OSError, ValueError):
            return False
    return True


def jsonable(value):
    if isinstance(value, Path):
        return str(value)
    if isinstance(value, dict):
        return {k:jsonable(v) for k,v in value.items()}
    if isinstance(value, (tuple,list)):
        return [jsonable(v) for v in value]
    return value


def prepare(source, compiler='', build_dir=None, logger=log):
    from .build import build_program, load_program
    source = Path(source).resolve()
    if source.suffix.lower() == '.elf':
        logger('加载并检查 ELF：' + str(source))
        return load_program(source)
    directory = Path(build_dir) if build_dir else BASE/'build'/source.stem
    logger('开始编译：' + str(source))
    return build_program(source, directory, compiler=compiler or None, log=logger)


def input_image(artifact, input_file):
    if not input_file:
        return artifact.dmem_words
    config = json.loads(Path(input_file).read_text(encoding='utf-8-sig'))
    return apply_inputs(artifact.dmem_words, config)


def doctor(compiler=None):
    from .build import discover_toolchain
    report = {'python':sys.executable, 'compiler_path':None,
              'serial_available':bool(importlib.util.find_spec('serial')),
              'elftools_available':bool(importlib.util.find_spec('elftools')),
              'protocol':{'WRITE_IMEM':1,'WRITE_DMEM':2,'RESET_CPU':3,'RUN':4,'READ_DMEM':5},
              'ports':[]}
    try:
        report['compiler_path'] = str(discover_toolchain(compiler or None))
    except (OSError, RuntimeError, ValueError) as exc:
        report['compiler_error'] = str(exc)
    if report['serial_available']:
        from serial.tools import list_ports
        report['ports'] = [{'device':p.device,'description':p.description} for p in list_ports.comports()]
    return report


def parser():
    p = argparse.ArgumentParser(description='RV32I UART桥接：无参数打开窗口，或使用命令行接口。')
    p.add_argument('--settings', type=Path, default=DEFAULT_SETTINGS_PATH)
    sub = p.add_subparsers(dest='command')
    gui = sub.add_parser('gui', help='打开窗口')
    gui.add_argument('--smoke-test', action='store_true', help=argparse.SUPPRESS)
    d = sub.add_parser('doctor', help='检查编译器、依赖与串口')
    d.add_argument('--compiler')
    b = sub.add_parser('build', help='编译C++或加载已有ELF')
    b.add_argument('source', type=Path)
    b.add_argument('--compiler')
    b.add_argument('--out', type=Path)
    inspect = sub.add_parser('inspect', help='检查已有ELF并显示镜像布局')
    inspect.add_argument('source', type=Path)
    run = sub.add_parser('run', help='编译/加载后自动RESET→WRITE→RUN→单次READ')
    run.add_argument('source', type=Path)
    for name in ('compiler','port','input-json'):
        run.add_argument('--'+name)
    run.add_argument('--build-dir', type=Path)
    run.add_argument('--output', type=Path, help='结果保存目录；自动模式下须指定或已在窗口记忆')
    run.add_argument('--baud', type=int)
    run.add_argument('--timeout', type=float)
    run.add_argument('--frame-gap', type=float)
    run.add_argument('--read-addr', type=number)
    run.add_argument('--read-count', type=number)
    run.add_argument('--kind', choices=['u32','i32','hex','utf8','raw'])
    run.add_argument('--offset', type=number)
    run.add_argument('--count', type=number)
    auto = run.add_mutually_exclusive_group()
    auto.add_argument('--auto-return', action='store_true', default=None)
    auto.add_argument('--no-auto-return', dest='auto_return', action='store_false')
    return p


def main(argv=None):
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, 'reconfigure'):
            stream.reconfigure(encoding='utf-8')
    args = parser().parse_args(argv)
    if args.command in (None, 'gui'):
        from .gui import launch
        return launch(args.settings, smoke_test=getattr(args, 'smoke_test', False))
    try:
        if args.command == 'doctor':
            result = doctor(args.compiler or load_settings(args.settings).compiler or None)
        elif args.command in ('build','inspect'):
            artifact = prepare(args.source, getattr(args,'compiler',''), getattr(args,'out',None))
            result = {'ok':True,'elf_path':str(artifact.elf_path),
                      'imem_words':len(artifact.imem_words),'dmem_words':len(artifact.dmem_words),
                      'metadata':artifact.metadata}
        else:
            from .result import decode_result, save_results
            from .session import run_session
            settings = load_settings(args.settings)
            mapping = {'compiler':'compiler','port':'port','baud':'baud','timeout':'timeout',
                       'frame_gap':'frame_gap','read_addr':'read_addr','read_count':'read_count',
                       'kind':'result_kind','offset':'result_offset','count':'result_count',
                       'input_json':'input_file','auto_return':'auto_return'}
            changes = {field:getattr(args,opt) for opt,field in mapping.items() if getattr(args,opt) is not None}
            if args.output is not None:
                changes['save_dir'] = str(args.output)
            settings = replace(settings, **changes).validate()
            if not settings.auto_return and not interactive_input():
                raise ValueError('非交互调用请启用自动交还：--auto-return，或在窗口设置中勾选自动交还。')
            if not settings.port:
                raise ValueError('请使用 --port 或窗口设置指定串口。')
            if settings.auto_return and not settings.save_dir:
                raise ValueError('自动交还请指定 --output 保存目录，或先在窗口中记忆保存路径。')
            output = ensure_output_directory(Path(settings.save_dir) if settings.save_dir else BASE/'results')
            decode_result(bytes(settings.read_count*4), settings.result_kind,
                          settings.result_offset, settings.result_count)
            artifact = prepare(args.source, settings.compiler, args.build_dir)
            data = run_session(artifact.imem_words, input_image(artifact,settings.input_file),
                               settings.read_addr,settings.read_count,settings.port,
                               baud=settings.baud,timeout=settings.timeout,frame_gap=settings.frame_gap,log=log)
            metadata = {**artifact.metadata,'elf_path':str(artifact.elf_path),
                        'port':settings.port,'baud':settings.baud,'read_word_address':settings.read_addr}
            try:
                saved = save_results(data,output,kind=settings.result_kind,offset=settings.result_offset,
                                     count=settings.result_count,metadata=metadata)
            except ValueError:
                fallback = save_results(data,output,kind='raw',metadata={**metadata,'decode_failed':True})
                log('解析失败，已保留原始数据：'+str(fallback['binary_path']))
                raise
            log('就绪：结果已保存到 '+str(saved['directory']))
            if not settings.auto_return:
                input('按 Enter 交还有效结果：')
            result = publish_handoff(data,saved,output)
        print(json.dumps(jsonable(result),ensure_ascii=False,allow_nan=False))
        return 0
    except KeyboardInterrupt:
        log('已取消。')
        return 130
    except Exception as exc:
        log('错误：'+str(exc))
        print(json.dumps({'ok':False,'error':str(exc)},ensure_ascii=False))
        return 1
