# RV32I 教学操作系统

这个目录包含内核、电脑端模拟内存和串口命令行、用户 C 库、十个可运行的程序和编译仿真工具。初次使用请看[操作指南](用户操作指南.pdf)，自己写程序请看[编程指南](用户编程指南.md)。Vivado 工程单独维护，接板前请看[硬件修改需求](Docs/硬件修改需求.md)。

## 先运行一次

在 PowerShell 中进入本目录，运行下列命令。演示使用临时磁盘，不改动正式的 64 MiB 文件。

```powershell
Set-Location -LiteralPath 'D:\temp\homework5'
python Computer/main.py --demo
```

演示启动内核，依次安装三个程序，运行 Hello。在 echo 挂起等待输入时，round 继续输出 Tick。电脑给 echo 发一行文本，两个程序执行完后系统关机。看到 `DEMO PASS` 表示自动流程走完。这里执行的是 Build/os.bin 里的 RISC-V 机器码。

## 自己输入命令

```powershell
python Computer/main.py --sim
```

等到“内核就绪”后按顺序输入。第一次使用时安装，以后可直接 run。输入文本前等到程序提示需要输入。

```text
list
load 1 hello
load 2 echo
load 3 round
run 1
run 2
run 3
input hello from PC
status
shutdown
```

- `load 1 hello` 安装 Build/hello.rvp，也接受带扩展名的完整路径。编号 1～16，已存在的编号不会被覆盖。
- `run 1` 单独启动已安装程序。同一程序只能有一个活跃实例。演示两个相同任务时，可将同一镜像安装到两个编号。
- `clear-data 1` 清除 1 号的全部持久化数据，保留程序。`delete 1` 一并删除程序和持久化数据，释放安装编号，保留电脑上的 `.rvp` 文件。
- 操作前用 `list` 和 `status` 核对编号，等待程序退出。两项操作均不可撤销。旧版存档可以继续使用，接板时请同步更新内核和电脑端。
- `input` 后接一行文字，回车结束。控制台使用 UTF-8，输入上限 127 字节。echo 的缓冲区为 96 字节，预留一个字符串结束字节。
- `shutdown` 请求系统保存后关机。等待“写回完成”后再复位。Ctrl+C 只断开电脑连接。
- 模拟模式默认使用 Build/sim_memory.bin。正式串口模式使用 Computer/memory.bin。两者独立，可用 `--memory` 指定另一个文件。新文件自动创建，已有文件不会被清空。前 16 KiB 永远不参与分配。

本机模拟器使用 MSYS2 UCRT64 的原生 GCC 编译为 Build/rv32.dll。若在新电脑上运行，请在 PATH 中提供 Python 3.10+ 和本机 gcc，或使用兼容的已编译 DLL。模拟只使用临时文件和本地资源，无需网络。

## 观察长时间运行的程序

进入模拟器后，用 `list` 确认 10 号空闲。输入 `load 10 longrun`，安装完成后输入 `run 10`。程序不需要输入，每完成 5% 显示一次进程号和进度。它会算到斐波那契数列第 5 亿项，校验结果的低 32 位，显示 `OK 0x7d65efc5` 后自行退出。运行时间取决于电脑或开发板速度。

想观察时间片轮转，可以将同一安装包装到另一个空闲编号，例如 `load 11 longrun`。依次输入 `run 10`、`run 11`，用 `status` 查看运行中的程序。两个进程都不会主动让出时间片，输出中的 `pid` 可用来区分它们。

## 自己写 C 程序

包含 `#include "rv32.h"` 并编写 `int main(void)`。用 xPack 工具链编译自己的源文件，或先试随包示例。

```powershell
python Tools/build.py Examples/calc.c
python Computer/main.py --sim
```

确认 8 号空闲后输入 `load 8 calc` 和 `run 8`，看到请求再输入 `input 12`。程序输出 144 并退出。计数器用 `load 9 counter` 安装，每次 `run 9` 都会把次数加一。更多用法见[用户编程指南](用户编程指南.md)。

## 接开发板

先按 [硬件文档](Docs/硬件修改需求.md) 完成连线，在 MEM IP 中加载 [os.coe](Build/os.coe)。打开电脑端后再释放 CPU 复位，确保能收到开机的第一个读页请求。

```powershell
python Computer/main.py --port COM5 --baud 12000000 --gap-ms 1
```

COM5 和波特率是示例，请与硬件保持一致。Windows 使用系统串口接口。其他系统的真实串口需要 pyserial。降低时钟后请重新计算定时器和串口参数。建议先用双方都支持的较低波特率和较长帧间隔联调。

## 重新编译与测试

```powershell
python Tools/build.py --tests
python Tools/check_images.py
python Test/test_system.py
python Test/test_delete.py
python Test/test_userlib.py --compile
.\Test\rtl.ps1
```

- 编译脚本在 `D:\vscode_work\rsicv_gcc` 下查找 xPack，支持 `--gcc-root` 或环境变量 `RISCV_GCC`。只编译内核可用 `--os-only`，只编译演示程序可用 `--apps-only`。也可以执行 `.\build.ps1 --tests`。
- `Test/test_system.py` 从机器码执行完整的软件测试，使用临时磁盘，不占用开发板。首次运行前用 `--tests` 构建所有镜像。
- `Test/test_delete.py` 检查删除、清空存档及重装。`Test/test_userlib.py` 运行新示例，加 `--compile` 还会从外部目录编译多文件程序。
- `Test/rtl.ps1` 读取本机 Vivado 源文件，使用 Icarus Verilog 联合仿真。可以传 `-SourceDir` 和 `-IvlRoot`。其余测试不依赖 Vivado 工程。
- 控制台若出现中文乱码，在 PowerShell 中先执行 `$env:PYTHONUTF8='1'`。

## 目录索引

| 位置 | 内容 |
|---|---|
| [OS/start.S](OS/start.S) | 复位、保存寄存器、切换进程和 MRET |
| [OS/kernel.c](OS/kernel.c) | 分页、调度、系统调用、程序安装、异步通信 |
| [OS/board.h](OS/board.h) | CSR、MMIO、内存布局和进程结构 |
| [UserLib/os.h](UserLib/os.h) | 简化的 ECALL 接口 |
| [UserLib/rv32.h](UserLib/rv32.h) | 用户库入口，提供输入输出、内存与持久化接口 |
| [Examples](Examples) | calc、counter 的源码 |
| Programs | hello、echo、round、[longrun](Programs/longrun.c) |
| [Computer/main.py](Computer/main.py) | 串口与模拟器公用的命令行 |
| [Computer/link.py](Computer/link.py) | 帧编解码、目录读取和磁盘后端 |
| Build | .elf、.map、.lst、.bin、.rvp、.hex 和 .coe |
| [系统设计](Docs/系统设计.md) | 页表、ASID、调度、系统调用 |
| [通信协议](Docs/通信协议.md) | 命令编号、地址位、安装、重发 |
| [测试记录](Docs/测试记录.md) | 已验证的功能和硬件边界 |

当前实现面向教学实验。删除会回收存储页，不逐字节擦除磁盘。项目未实现完整 C 标准库、断电事务恢复或完整文件系统。
