# RV32I UART 桥接程序

从电脑选择裸机 C++ 源文件或 RV32I ELF，把指令和数据装入 FPGA，启动程序并读回结果。窗口和命令行共用同一套装载、串口和结果处理代码。

## 打开窗口

在项目目录双击 `START.bat`，也可以运行 `python -m riscv_bridge`。窗口使用 Windows Python 的 Tkinter，串口和 ELF 依赖已随项目放在 `_vendor`。

1. 通过「设置编译器路径」指定支持 RV32I/ILP32 的裸机 RISC-V G++ 可执行文件；需要时可先取消启动时的文件选择框。已有符合下文内存约定的 ELF 可直接加载。
2. 用「选择 C++ / ELF」选好文件。窗口自动编译或检查 ELF，准备就绪后启用「发送并运行」。源码变更后用「重新编译 / 加载」刷新镜像。
3. 点击「发送并运行」，确认串口、波特率、超时、读回范围、结果格式及可选输入 JSON，再确认发送。串口默认 `1,000,000 baud`、`8N1`，须与 FPGA 一致。
4. 收齐结果后，窗口保存文件并显示预览。首次保存会询问目录，之后沿用已记忆的目录。可以调整有效范围或解释格式，再用「保存 / 重新解释结果」。点击「交还有效结果」发布该范围。勾选「自动交还」后，保存完成即发布。目录和开关都保存在项目的 `settings.json`。

## 命令行

在项目目录用 PowerShell 运行。将示例编译器路径和 `COM3` 换成实际值。`--compiler` 接受 G++ 可执行文件或工具链目录。`doctor` 和 `run` 可沿用窗口记忆的编译器路径，显式参数优先。单独使用 `build` 时可指定路径，也可让程序从 `PATH` 或项目内的 `toolchains` 查找。`doctor` 的 `compiler_path` 为空时，查看 `compiler_error`。

```powershell
python -m riscv_bridge doctor
python -m riscv_bridge build .\examples\sum.cpp --compiler 'C:\Toolchains\riscv\bin\riscv-none-elf-g++.exe' --out .\build\sum
python -m riscv_bridge inspect .\build\sum\program.elf
python -m riscv_bridge run .\build\sum\program.elf --port COM3 --input-json .\examples\input.json --read-addr 0x1E00 --read-count 1 --kind u32 --offset 0 --count 1 --auto-return --output .\results
```

`run` 的文件参数也接受 C++ 源码。自动交还时，标准输出返回一条 JSON，过程日志写到标准错误。调用方先检查退出码和本次 JSON 的 `ok`。自动模式默认沿用已记忆的保存目录，也可用 `--output` 明确指定。交互终端可用 `--no-auto-return`，保存后按 Enter 交还。

## 输入、读回与交还

- 输入 JSON 的 `writes` 是写入列表。每项用 `address` 指定 **CPU 字节地址**，用 `type` 选择 `u32` 或 `i32`，用 `values` 提供连续的 32 位值。地址须按 4 字节对齐，整个写入范围须在 `0x1000` 至 `0x67FF`。例如 [examples/input.json](examples/input.json) 从字节地址 `0x1000` 写入 `10`。输入在 ELF 初始化值和 BSS 零值之后应用。
- `--read-addr` 是 **DMEM 字地址**，等于 CPU 字节地址除以 4。`--read-count` 是读回字数，默认从 `0x1E00` 读 `512` 字，对应 `0x7800` 至 `0x7FFF`。`--offset` 是相对本次读回首字节的偏移。`--count` 对 `u32`、`i32`、`hex` 按 32 位字计，对 `utf8`、`raw` 按字节计。
- 每次保存生成独立的 `run-…` 目录。`result.bin` 保留完整读回字节，`result.json` 保存解析后的 `values`、类型、范围和构建及串口元数据。交还时在该目录写入仅含有效范围的 `effective.bin`，随后在保存根目录更新 `latest_result.json`，其中包含结果文件路径和有效值。`latest_result.json` 指向最新一次**成功交还**，可能早于最近一次失败的任务。

## Windows C++ 调用示例

用 Windows 本机 C++17 编译器构建 [examples/host_call.cpp](examples/host_call.cpp)。下例使用 Windows 版 MinGW-w64 G++。提前在窗口记住 RISC-V 交叉编译器路径，或将它放在 `PATH`。运行求和示例时使用默认读回起始字地址 `0x1E00`。

```powershell
g++ -std=c++17 -municode .\examples\host_call.cpp -o .\host_call.exe
$bridge = (Get-Location).Path
$python = (Get-Command python).Source
$source = (Resolve-Path .\examples\sum.cpp).Path
.\host_call.exe $python $bridge $source COM3 .\results
```

`host_call.exe` 为每次调用创建独立的输出目录，以自动交还模式启动 Python，等待成功退出，再从本次 `effective.bin` 读取一个小端 `u32`。`examples/sum.cpp` 由 RISC-V G++ 编译，在 FPGA 上计算。默认输入下，预期结果是 `55`。

## 裸机程序约定

构建使用 C++17、RV32I、ILP32 和小端序。支持小型裸机程序、常量及静态数据，提供 `memcpy`、`memmove`、`memset` 和 `memcmp`。工具链的 `libgcc` 也须兼容 RV32I。当前运行环境不提供操作系统调用、异常、RTTI、需要启动时执行的全局构造函数或线程局部存储。程序通过写入 `.result` 交出输出，`main` 返回后跳到结束地址。

| CPU 字节地址 | 用途 |
| --- | --- |
| `0x0000–0x0FFB` | IMEM，入口为 `0x0000` |
| `0x0FFC–0x0FFF` | IMEM 结束自环，机器码 `0x0000006F` |
| `0x1000–0x67FF` | DMEM 静态区，存放 `.rodata`、`.data`、`.bss` 和输入 |
| `0x6800–0x77FF` | 栈区，初始 `sp=0x7800` |
| `0x7800–0x7FFF` | DMEM 结果区，可用 `__attribute__((section(".result")))` 放置输出变量 |

## FPGA 端配合与验证

每次事务按 `RESET_CPU (03) → WRITE_IMEM (01) → WRITE_DMEM (02) → RUN (04) → READ_DMEM (05)` 发送。两类 WRITE 各发送多帧，READ 只发一帧。FPGA 必须保存 READ 请求，等 `run_finish` 后按递增字地址返回指定数量的 `05` 数据帧。电脑等待完整回包并校验，遇到超时、校验错误或地址不符即报告失败。

[板端修改建议](../Verilog远程控制与读回修改建议.md) 说明了五条命令、完成锁存及读回时序。实板使用前须加载实现这些约定的 RTL。9 字节帧使用 `SUM8`，可检查部分传输错误。协议没有写入 ACK 或任务 ID，电脑端的「已发送」仅表示电脑端完成发送，同址且校验正确的旧回包也无法仅凭协议辨别。

运行 `python run_tests.py` 可检查软件流程。Tk 窗口启动检查已通过。Windows C++ 示例已用本机 G++ 编译，并通过模拟子进程验证了中文及空格路径、读取有效值 `55` 和子进程失败时拒绝读结果。`doctor` 在交付环境未找到 RISC-V G++，也未枚举到 COM 口。真实 RISC-V 交叉编译用例因缺工具链跳过，FPGA 实板往返尚待验证。
