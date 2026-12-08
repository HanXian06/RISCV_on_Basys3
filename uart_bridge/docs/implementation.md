# UART 桥接实施记录

项目提供 C++ 编译、UART 装载与结果读回功能。功能及协议见[电脑端功能报告](../../电脑端桥接程序功能报告.md)和[板端修改建议](../../Verilog远程控制与读回修改建议.md)。

## 模块及接口

| 模块 | 职责 |
| --- | --- |
| `build`、`elf`、`runtime` | `discover_toolchain(explicit=None)` 定位现有 G++。`build_program(source, build_dir, compiler=None, log=None)` 构建 ELF，`load_program(elf_path)` 直接装载。两者返回 `BuildResult`，包含 ELF 路径、IMEM 与 DMEM 字地址映射、默认读回范围和元数据。 |
| `protocol`、`session` | `run_session(imem_words, dmem_words, read_addr, read_count, port, ...)` 完成一次 UART 事务，返回全部读回字节。可注入 `serial_factory`，用于模拟设备的分片响应。 |
| `result`、`handoff` | `decode_result` 解释有效范围，`save_results` 保存完整二进制和 JSON。`apply_inputs` 将输入按字节地址覆盖到 DMEM 镜像，`publish_handoff` 写本次 `effective.bin` 后更新 `latest_result.json`。 |
| `gui`、`cli` | 窗口和命令行共同调用上述接口。窗口保存编译器路径、串口与结果参数、保存目录和自动交还设置。`host_call.cpp` 演示 Windows 原生程序调用。 |

## 协议和装载范围

- 请求和回包均为 `AA CMD addr16LE value32LE SUM8`。校验和包括 `CMD`、地址和数据字节。命令为 `01 WRITE_IMEM`、`02 WRITE_DMEM`、`03 RESET_CPU`、`04 RUN`、`05 READ_DMEM`。电脑端在 RUN 后发送唯一一条 READ，随后验证连续字地址的 `05` 回包。
- IMEM 共 4096 字节，末字是 `0x0FFC` 的 `0x0000006F`。DMEM 静态区为 `0x1000–0x67FF`，栈区为 `0x6800–0x77FF`，初始 `sp=0x7800`，结果区为 `0x7800–0x7FFF`。装载器填充未用 IMEM 字、初始化 BSS 和结果区，并保留合法 ELF 的结果初值。启动汇编保留电脑端预装的数据。

## 检查与待验证项

- 项目支持配置编译器路径、查找现有工具链，并用 `doctor` 检查环境。Python 依赖放在项目 `_vendor`。
- `python run_tests.py` 覆盖协议、模拟串口、ELF 测试件及结果交还，真实 G++ 编译用例因缺工具链跳过。Tk 窗口启动检查退出码为 0。Windows C++ 示例用本机 G++ 编译后，通过模拟子进程验证路径、取值与失败处理。`doctor` 未枚举到 COM 口。
- FPGA 实板往返待加载配套远程命令 RTL 后验证。现有协议没有写入 ACK 或任务 ID，软件只能确认本机发送过程和已收完整回包的格式。
