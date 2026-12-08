"""Small desktop workflow. Worker threads never access Tk widgets."""
import queue
import threading
import tkinter as tk
from dataclasses import replace
from pathlib import Path
from tkinter import filedialog, messagebox, ttk
from tkinter.scrolledtext import ScrolledText

from . import BASE
from .config import Settings, load_settings, save_settings
from .handoff import publish_handoff


class BridgeWindow:
    def __init__(self, root, settings_path, smoke_test=False):
        self.root, self.settings_path = root, Path(settings_path)
        self.events = queue.Queue()
        self.active = False
        self.cancel = threading.Event()
        self.artifact = self.payload = self.saved = None
        self.received_options = None
        self.delivered = False
        self.closing = False
        try:
            self.settings = load_settings(settings_path)
            settings_error = ''
        except (ValueError, OSError) as exc:
            self.settings = Settings()
            settings_error = str(exc)
        root.title('RV32I · UART 桥接程序')
        root.geometry('1000x800')
        root.minsize(820, 620)
        root.option_add('*Font', ('Microsoft YaHei UI', 10))
        frame = ttk.Frame(root, padding=18)
        frame.pack(fill='both', expand=True)
        ttk.Label(frame, text='RV32I UART 桥接', font=('Microsoft YaHei UI', 18, 'bold')).pack(anchor='w', pady=(0, 12))
        self.source = tk.StringVar(value=self.settings.last_source)
        row = ttk.Frame(frame)
        row.pack(fill='x')
        ttk.Entry(row, textvariable=self.source, state='readonly').pack(side='left', fill='x', expand=True)
        self.choose_button = ttk.Button(row, text='选择 C++ / ELF', command=self.choose_source)
        self.choose_button.pack(side='left', padx=(8,0))
        self.compiler_label = tk.StringVar()
        ttk.Label(frame, textvariable=self.compiler_label, wraplength=940).pack(anchor='w', pady=(6,10))
        buttons = ttk.Frame(frame)
        buttons.pack(fill='x')
        self.build_button = ttk.Button(buttons, text='重新编译 / 加载', command=self.build)
        self.build_button.pack(side='left')
        self.send_button = ttk.Button(buttons, text='发送并运行', command=self.send)
        self.send_button.pack(side='left', padx=8)
        self.stop_button = ttk.Button(buttons, text='停止电脑端事务', command=self.cancel.set)
        self.stop_button.pack(side='left')
        self.params_button = ttk.Button(buttons, text='串口与结果参数', command=self.parameters)
        self.params_button.pack(side='right')
        preferences = ttk.Frame(frame)
        preferences.pack(fill='x', pady=10)
        ttk.Button(preferences, text='设置编译器路径', command=self.choose_compiler).pack(side='left')
        ttk.Button(preferences, text='设置保存目录', command=self.choose_save_dir).pack(side='left', padx=8)
        self.auto = tk.BooleanVar(value=self.settings.auto_return)
        self.auto_button = ttk.Checkbutton(preferences, text='自动交还结果', variable=self.auto, command=self.auto_changed)
        self.auto_button.pack(side='left')
        self.save_label = tk.StringVar()
        ttk.Label(frame, textvariable=self.save_label, wraplength=940).pack(anchor='w')
        self.status = tk.StringVar(value='就绪：请选择源文件。')
        ttk.Label(frame, textvariable=self.status, font=('Microsoft YaHei UI',11,'bold')).pack(anchor='w', pady=10)
        ttk.Label(frame, text='执行记录').pack(anchor='w')
        self.logs = ScrolledText(frame, height=11, wrap='word', state='disabled')
        self.logs.pack(fill='both', expand=True, pady=(4,10))
        ttk.Label(frame, text='结果预览（最多显示前 80 个值）').pack(anchor='w')
        self.preview = ScrolledText(frame, height=6, wrap='word', state='disabled')
        self.preview.pack(fill='both', expand=True, pady=4)
        bottom = ttk.Frame(frame)
        bottom.pack(fill='x', pady=(8,0))
        self.save_button = ttk.Button(bottom, text='保存 / 重新解释结果', command=self.save_payload)
        self.save_button.pack(side='left')
        self.return_button = ttk.Button(bottom, text='交还有效结果', command=self.handoff)
        self.return_button.pack(side='left', padx=8)
        root.protocol('WM_DELETE_WINDOW', self.close)
        self.refresh_labels()
        self.update_buttons()
        root.after(60, self.poll)
        if settings_error:
            root.after(80, lambda: messagebox.showwarning('配置未加载，使用默认值',settings_error,parent=root))
        if smoke_test:
            root.after(250, root.destroy)
        else:
            root.after(150, self.choose_source)

    def log(self, text):
        self.logs.configure(state='normal')
        self.logs.insert('end', str(text)+'\n')
        self.logs.see('end')
        self.logs.configure(state='disabled')

    def refresh_labels(self):
        try:
            from .build import discover_toolchain
            compiler = discover_toolchain(self.settings.compiler or None)
            self.compiler_label.set('编译器：'+str(compiler))
        except Exception:
            self.compiler_label.set('编译器：未配置')
        self.save_label.set('默认保存目录：'+(self.settings.save_dir or '尚未设置，首次接收完成后询问'))

    def remember(self):
        save_settings(self.settings, self.settings_path)
        self.refresh_labels()

    def update_buttons(self):
        for button in (self.choose_button,self.build_button,self.params_button,self.auto_button):
            button.configure(state='disabled' if self.active else 'normal')
        self.send_button.configure(state='normal' if self.artifact is not None and not self.active else 'disabled')
        self.stop_button.configure(state='normal' if self.active else 'disabled')
        self.save_button.configure(state='normal' if self.payload is not None and not self.active else 'disabled')
        self.return_button.configure(state='normal' if self.saved is not None and not self.active and not self.delivered else 'disabled')

    def worker(self, function, callback, status):
        if self.active:
            return
        self.active = True
        self.cancel.clear()
        self.status.set(status)
        self.update_buttons()
        def work():
            try:
                self.events.put(('success',callback,function()))
            except Exception as exc:
                self.events.put(('error',str(exc)))
        threading.Thread(target=work,daemon=True).start()

    def poll(self):
        try:
            while True:
                event = self.events.get_nowait()
                if event[0] == 'log':
                    self.log(event[1])
                elif event[0] == 'success':
                    self.active = False
                    if not self.closing:
                        try:
                            event[1](event[2])
                        except Exception as exc:
                            self.show_error(str(exc))
                    self.update_buttons()
                elif event[0] == 'error':
                    self.active = False
                    if not self.closing:
                        self.show_error(event[1])
                    self.update_buttons()
        except queue.Empty:
            pass
        if self.closing and not self.active:
            self.root.destroy()
        else:
            self.root.after(60,self.poll)

    def show_error(self, text):
        self.status.set('任务未完成：'+text.splitlines()[0])
        self.log(text)
        messagebox.showerror('任务未完成',text,parent=self.root)

    def choose_source(self):
        if self.active:
            return
        selected = filedialog.askopenfilename(parent=self.root,title='选择 C++ 源文件或已编译 ELF',
            initialdir=str(Path(self.source.get()).parent) if self.source.get() else str(BASE/'examples'),
            filetypes=[('C++ / ELF','*.cpp *.cc *.cxx *.c++ *.C *.elf'),('所有文件','*.*')])
        if selected:
            self.source.set(selected)
            self.settings.last_source = selected
            self.remember()
            self.artifact = None
            self.build()

    def choose_compiler(self):
        if self.active:
            return
        path = filedialog.askopenfilename(parent=self.root,title='选择 RISC-V gcc/g++ 可执行文件',
                                         filetypes=[('可执行文件','*.exe'),('所有文件','*.*')])
        if path:
            self.settings.compiler = path
            self.remember()

    def choose_save_dir(self):
        selected = filedialog.askdirectory(parent=self.root,title='选择结果保存目录',initialdir=self.settings.save_dir or str(BASE))
        if selected:
            self.settings.save_dir = selected
            self.remember()
        return selected

    def auto_changed(self):
        self.settings.auto_return = self.auto.get()
        self.remember()

    def build(self):
        if self.active or not self.source.get():
            return
        from .cli import prepare
        source, compiler = self.source.get(), self.settings.compiler
        self.artifact = None
        self.payload = self.saved = self.received_options = None
        self.delivered = False
        self.preview.configure(state='normal')
        self.preview.delete('1.0','end')
        self.preview.configure(state='disabled')
        self.worker(lambda:prepare(source,compiler,logger=lambda x:self.events.put(('log',x))),
                    self.built,'编译 / 检查 ELF 中……')

    def built(self, artifact):
        self.artifact = artifact
        self.status.set(f'准备就绪：IMEM {len(artifact.imem_words)} 字，DMEM {len(artifact.dmem_words)} 字。')
        self.log('构建产物：'+str(artifact.elf_path))

    def parameters(self):
        if self.active:
            return False
        window = tk.Toplevel(self.root)
        window.title('发送前确认串口与结果参数')
        window.transient(self.root)
        window.grab_set()
        body = ttk.Frame(window,padding=16)
        body.pack(fill='both',expand=True)
        try:
            from serial.tools import list_ports
            ports = [p.device for p in list_ports.comports()]
        except Exception:
            ports = []
        fields = [
            ('串口','port',self.settings.port,ports),
            ('波特率（须与FPGA一致）','baud',str(self.settings.baud),['115200','1000000','2000000','8000000']),
            ('计算及回传总超时 / 秒','timeout',str(self.settings.timeout),None),
            ('发送帧间隔 / 毫秒','gap',str(self.settings.frame_gap*1000),None),
            ('读取起始字地址','read_addr',hex(self.settings.read_addr),None),
            ('读取字数','read_count',str(self.settings.read_count),None),
            ('结果类型','result_kind',self.settings.result_kind,['u32','i32','hex','utf8','raw']),
            ('有效数据偏移 / Byte','result_offset',str(self.settings.result_offset),None),
            ('有效数量（空=全部）','result_count','' if self.settings.result_count is None else str(self.settings.result_count),None),
            ('可选输入 JSON 路径','input_file',self.settings.input_file,None),
        ]
        variables = {}
        for row,(label,name,value,choices) in enumerate(fields):
            ttk.Label(body,text=label).grid(row=row,column=0,sticky='w',padx=(0,12),pady=5)
            variable = tk.StringVar(value=value)
            variables[name] = variable
            widget = ttk.Combobox(body,textvariable=variable,values=choices,width=48) if choices is not None else ttk.Entry(body,textvariable=variable,width=50)
            if name == 'result_kind':
                widget.configure(state='readonly')
            widget.grid(row=row,column=1,sticky='ew',pady=5)
        ttk.Label(body,text='8N1；读地址单位为word，结果偏移单位为Byte。无需发送GET_STATUS。').grid(row=len(fields),column=0,columnspan=2,sticky='w',pady=8)
        result = []
        def confirm():
            try:
                values = {name:variable.get().strip() for name,variable in variables.items()}
                options = replace(self.settings,port=values['port'],baud=int(values['baud']),
                    timeout=float(values['timeout']),frame_gap=float(values['gap'])/1000,
                    read_addr=int(values['read_addr'],0),read_count=int(values['read_count'],0),
                    result_kind=values['result_kind'],result_offset=int(values['result_offset'],0),
                    result_count=int(values['result_count'],0) if values['result_count'] else None,
                    input_file=values['input_file']).validate()
                from .result import decode_result
                decode_result(bytes(options.read_count*4),options.result_kind,options.result_offset,options.result_count)
                self.settings = options
                self.remember()
                result.append(True)
                window.destroy()
            except Exception as exc:
                messagebox.showerror('参数无效',str(exc),parent=window)
        ttk.Button(body,text='确认参数',command=confirm).grid(row=len(fields)+1,column=1,sticky='e',pady=8)
        self.root.wait_window(window)
        return bool(result)

    def send(self):
        if self.active or self.artifact is None or not self.parameters():
            return
        if not self.settings.port:
            self.show_error('请先指定串口。')
            return
        from .cli import input_image
        from .session import run_session
        options = replace(self.settings)
        artifact = self.artifact
        self.payload = self.saved = None
        self.delivered = False
        self.preview.configure(state='normal')
        self.preview.delete('1.0','end')
        self.preview.configure(state='disabled')
        self.received_options = options
        def transfer():
            image = input_image(artifact,options.input_file)
            return run_session(artifact.imem_words,image,options.read_addr,options.read_count,
                options.port,baud=options.baud,timeout=options.timeout,frame_gap=options.frame_gap,
                log=lambda x:self.events.put(('log',x)),cancel_event=self.cancel)
        self.worker(transfer,self.received,'正在发送程序并等待读回结果……')

    def received(self, payload):
        self.payload = payload
        self.status.set(f'就绪：已接收 {len(payload)} Byte，准备保存。')
        self.root.update_idletasks()
        self.save_payload()

    def save_payload(self):
        if self.payload is None or self.active:
            return
        if not self.settings.save_dir or not Path(self.settings.save_dir).is_dir():
            if not self.choose_save_dir():
                self.status.set('就绪：结果仍在内存中，点击保存结果后再交还。')
                self.update_buttons()
                return
        from .result import save_results
        options = self.settings
        original = self.received_options
        metadata = {**self.artifact.metadata,'elf_path':str(self.artifact.elf_path),
                    'port':original.port,'baud':original.baud,'read_word_address':original.read_addr}
        try:
            self.saved = save_results(self.payload,Path(options.save_dir),kind=options.result_kind,
                offset=options.result_offset,count=options.result_count,metadata=metadata)
        except ValueError as exc:
            raw = save_results(self.payload,Path(options.save_dir),kind='raw',metadata={**metadata,'decode_failed':True})
            self.saved = None
            self.log('解析失败，已保留原始字节：'+str(raw['binary_path']))
            self.show_error(str(exc)+'\n请在参数中修改结果类型或范围，再点击保存。')
            self.update_buttons()
            return
        self.delivered = False
        values = self.saved['decoded']['values']
        self.preview.configure(state='normal')
        self.preview.delete('1.0','end')
        self.preview.insert('end',str(values[:80]))
        self.preview.configure(state='disabled')
        self.log('结果已保存：'+str(self.saved['directory']))
        self.status.set('就绪：结果已保存，等待交还。')
        if options.auto_return:
            self.handoff()
        self.update_buttons()

    def handoff(self):
        if self.payload is None or self.saved is None:
            return
        try:
            result = publish_handoff(self.payload,self.saved,Path(self.settings.save_dir))
            self.delivered = True
            self.status.set('就绪：有效结果已交还，可开始下一任务。')
            self.log('交还文件：'+str(Path(self.settings.save_dir)/'latest_result.json'))
            self.log('有效值：'+str(result['values'][:80]))
            self.update_buttons()
        except Exception as exc:
            self.show_error(str(exc))

    def close(self):
        if self.active:
            if not messagebox.askyesno('停止任务','停止电脑端事务并退出？这不会自动复位FPGA。',parent=self.root):
                return
            self.cancel.set()
            self.closing = True
            self.status.set('正在等待工作线程退出……')
        else:
            self.root.destroy()


def launch(settings_path, smoke_test=False):
    root = tk.Tk()
    BridgeWindow(root,settings_path,smoke_test=smoke_test)
    root.mainloop()
    return 0
