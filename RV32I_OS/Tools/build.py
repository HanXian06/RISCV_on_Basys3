"""Build the firmware and application images with the local xPack tools."""
from pathlib import Path
import argparse, os, struct, shutil, subprocess, re, tempfile
from concurrent.futures import ThreadPoolExecutor

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "Build"
PAGE = 4096
CC = "riscv-none-elf-"
EXT = ".exe" if os.name == "nt" else ""
def tools(path):
    name = CC + "gcc" + EXT
    if path:
        p = Path(path)
        if p.is_file(): return p.parent
        if p.is_dir():
            hits = sorted(p.rglob(name))
            if hits: return hits[-1].parent
    found = shutil.which(name)
    if found: return Path(found).parent
    raise SystemExit("Set RISCV_GCC or pass --gcc-root <xPack folder>")

def run(tool,*args):
    prog = str(BIN / (CC + tool + EXT))
    return subprocess.check_output([prog,*map(str,args)],cwd=ROOT).decode("utf-8","replace")

FLAGS = ["-march=rv32i", "-mabi=ilp32", "-Os", "-ffreestanding", "-fno-pic",
         "-mno-relax", "-msmall-data-limit=0", "-nostdlib", "-fno-stack-protector",
         "-Wall", "-Wextra", "-IUserLib", "-finput-charset=UTF-8", "-fexec-charset=UTF-8"]

def build_library():
    # 按函数分节，应用只链接用到的部分。内核不依赖用户库。
    with tempfile.TemporaryDirectory(dir=OUT/"tmp") as tmp:
        obj = (Path(tmp)/"rv32.o").relative_to(ROOT)
        lib = obj.with_name("libuser.a")
        run("gcc", *FLAGS, "-Werror", "-ffunction-sections", "-fdata-sections",
            "-c", "UserLib/rv32.c", "-o", obj)
        run("ar", "rcs", lib, obj)
        (ROOT/lib).replace(OUT/"libuser.a")

def compile_image(name, kernel=False, sources=None, custom=False):
    # 编译输出和模拟器的磁盘都用 .bin，不能把存档当成旧的编译结果。
    target = OUT/(name+".bin")
    if target.exists() and target.stat().st_size > 31*PAGE:
        raise RuntimeError(f"为保护已有文件，不能覆盖 {target}，请使用 --name 换名")
    prefix = "OS" if kernel else "UserLib"
    ld = "OS/kernel.ld" if kernel else "UserLib/user.ld"
    elf = "Build/"+name+".elf"
    flags = FLAGS.copy()
    if not custom: flags.append("-Werror")
    if kernel:
        flags[0] = "-march=rv32i_zicsr"
        sources = ["OS/kernel.c"]
    else:
        flags += ["-ffunction-sections", "-fdata-sections", "-Wl,--gc-sections"]
    # 使用 rv32i/ilp32 的软件乘除法，处理普通 C 的 * / %。
    libs = [] if kernel else ["Build/libuser.a", "-lgcc"]
    run("gcc", *flags, "-T", ld, "-Wl,-Map=Build/"+name+".map",
        prefix+"/start.S", *sources, *libs, "-o", elf)
    # 分享链接映射时不带本机的用户目录和工具链绝对路径。
    mapfile = OUT/(name+".map")
    text = mapfile.read_bytes()
    for path, label in ((ROOT, b"."), (BIN.parent, b"<xPack>")):
        for spelling in (str(path), path.as_posix()):
            text = text.replace(os.fsencode(spelling), label)
    mapfile.write_bytes(text)
    listing = run("objdump","-d","-M","no-aliases",elf)
    (OUT/(name+".lst")).write_text(listing,encoding="utf8")
    allowed = set("""lui auipc jal jalr beq bne blt bge bltu bgeu lb lh lw lbu lhu sb sh sw
        addi slti sltiu xori ori andi slli srli srai add sub sll slt sltu xor srl sra or and
        csrrw csrrs ecall mret""".split())
    if not kernel: allowed -= {"csrrw", "csrrs", "mret"}
    # Data tables can share .text. Check decoded opcodes in code only.
    syms = {parts[-1]: int(parts[0],16) for parts in (t.split() for t in run("nm",elf).splitlines())
            if len(parts)==3}
    for line in listing.splitlines():
        m = re.match(r"\s*([0-9a-f]+):\s+([0-9a-f]+)\s+(\S+)", line)
        if m and int(m[1],16)<syms["__instructions_end"] and (len(m[2])!=8 or m[3] not in allowed):
            raise RuntimeError("unsupported instruction: "+line)
    run("objcopy","-O","binary",elf,target)
    raw = target.read_bytes()
    if kernel:
        free = syms["__stack_free"]
        assert len(raw)<=16384 and free>=1024
        raw = raw.ljust(16384,b"\x00")
        target.write_bytes(raw)
        lines = [f"{x[0]:08x}" for x in struct.iter_unpack("<I",raw.ljust(128*1024,b"\0"))]
        (OUT/"os.hex").write_text("\n".join(lines)+"\n",encoding="ascii")
        (OUT/"os.coe").write_text("memory_initialization_radix=16;\nmemory_initialization_vector=\n"+
                                  ",\n".join(lines)+";\n",encoding="ascii")
        print(f"os: RAM {16384-free} bytes | available stack {free} bytes")
    else:
        total=(syms["__image_end"]+PAGE-1)//PAGE
        ro=syms["__code_end"]//PAGE
        assert 1<=ro<=total<=31
        raw = raw.ljust(total*PAGE,b"\0")
        target.write_bytes(raw)
        (OUT/(name+".rvp")).write_bytes(struct.pack("<4sBBH",b"RV5P",ro,total,1)+raw)
        print(f"Build/{name}.rvp: {total} page(s), {ro} read-only")

if __name__=="__main__":
    ap=argparse.ArgumentParser()
    ap.add_argument("sources", nargs="*", type=Path, help="一个或多个用户 .c 源文件，合成一个程序")
    ap.add_argument("--name", help="输出名，默认取第一个源文件名（不含扩展名）")
    ap.add_argument("--gcc-root",default=os.getenv("RISCV_GCC","D:/vscode_work/rsicv_gcc"))
    ap.add_argument("--tests",action="store_true")
    mode=ap.add_mutually_exclusive_group()
    mode.add_argument("--apps-only",action="store_true")
    mode.add_argument("--os-only",action="store_true")
    opts=ap.parse_args()
    if opts.name is not None and not opts.sources: ap.error("--name 需要指定 .c 文件")
    if opts.sources and (opts.tests or opts.os_only or opts.apps_only):
        ap.error("编译自己的程序时只需指定 .c 文件和可选的 --name 或 --gcc-root")
    builtin={s.stem.lower():s for folder in ("Programs","Examples","Test")
             for s in (ROOT/folder).glob("*.c") if s.name!="rv32.c"}
    targets=[]
    if opts.sources:
        src=[s.resolve() for s in opts.sources]
        for s in src:
            if s.suffix!=".c" or not s.is_file(): ap.error(f"找不到 C 源文件 {s}")
        name=opts.name if opts.name is not None else src[0].stem
        if not re.fullmatch("[A-Za-z0-9_][A-Za-z0-9_-]{0,63}", name):
            ap.error("请用 --name myapp 指定英文、数字、下划线或连字符组成的输出名")
        key=name.lower()
        if (key in ("os","rv32","libuser","sim_memory","memory") or re.fullmatch("con|prn|aux|nul|com[0-9]|lpt[0-9]",key)
                or (key in builtin and src != [builtin[key]])):
            ap.error("输出名已保留，请改用 --name myapp")
        targets.append((name,False,src,True))
    else:
        if not opts.apps_only: targets.append(("os",True))
        for s in sorted(builtin.values()):
            if s.parent.name=="Test":
                if not opts.tests: continue
            elif opts.os_only: continue
            targets.append((s.stem,False,[s.relative_to(ROOT)]))
    BIN=tools(opts.gcc_root)
    OUT.mkdir(exist_ok=True)
    (OUT/"tmp").mkdir(exist_ok=True)
    os.environ["TMP"]=os.environ["TEMP"]=os.environ["TMPDIR"]=str(OUT/"tmp")
    try:
        if any(not t[1] for t in targets): build_library()
        with ThreadPoolExecutor(3) as pool:
            jobs=[pool.submit(compile_image,*item) for item in targets]
            for j in jobs: j.result()
    except (subprocess.CalledProcessError, OSError, RuntimeError) as exc:
        raise SystemExit(f"编译失败，请检查上方提示。未更新失败程序的 .rvp 文件。{exc}") from None
