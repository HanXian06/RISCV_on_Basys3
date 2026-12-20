# RISCV_on_Basys3
建议上传代码时按模块先创建Branch，再上传至对应Branch中。

如需PR至main分支，建议对所在模块进行仿真并验证功能正确；建议仿真文件、波形等上传至对应Branch，但不用PR至main分支。

上传后请维护者按时间倒序修改README，说明本次维护更新内容以及项目开展情况；各Branch的README不做要求（如果你没有时间的话）。

## 12/20 修改: 刘成旭
最终提交版本,相比上一版只修改了波特率参数,演示程序将在一个不相连的分支上提交

## 12/14 修改：陈珂乐
已完成100MHz下的时序收敛，现将整体工程打包提交。

其中os.coe需要在MEM的IP配置中，选用预加载。

RV32I_OS软件使用说明待给出，我这里先打包提交了。

以下给出本地综合实现需要的Tcl指令，必须使用相同的优化策略才能保证时序收敛。
```Tcl
# ============================================
# RISCV_PLUS 100MHz Timing Optimization
# Vivado 2019.1
# FPGA: xc7a35tcpg236-1
# ============================================

# 1. Synthesis Strategy
set_property STRATEGY {Vivado Synthesis Defaults} [get_runs synth_1]

# 2. Implementation Strategy
set_property STRATEGY {Vivado Implementation Defaults} [get_runs impl_1]

# 3. Opt Design
set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE Default [get_runs impl_1]

# 4. Power Optimization
set_property STEPS.POWER_OPT_DESIGN.IS_ENABLED false [get_runs impl_1]

# 5. Place Design
set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE Default [get_runs impl_1]

# 6. Post-Place Power Optimization
set_property STEPS.POST_PLACE_POWER_OPT_DESIGN.IS_ENABLED false [get_runs impl_1]

# 7. Post-Place Physical Optimization
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]

# 8. Route Design
set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]

# 9. Post-Route Physical Optimization
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
```

## 12/13 修改：蔡铭瑜
TIMER模块：
现采用的参数是针对0.1ms和100MHz的时钟，后续如更换时长或时钟需修改参数；其中的清零信号的优先级高于使能信号的优先级

## 12/13 修改：蔡铭瑜
MMIO模块：
地址对应的作用模块和对应的操作如下
0x000   │ 定时器  运行（en=1, 不清零）                  
0x001   │ 定时器  暂停（en=0, 不清零，保留计数值）       
0x002   │ 定时器  清零（en=0 + clr 一拍，清完停在 0）    
────────┼──────────────────────────────────────────────
0x100   │ 串口 IO   地址帧                    
0x101   │ 串口 IO   数据帧     
0x102   │ 串口 IO   完成帧                       
0x103   │ 串口 Mem  地址帧         
0x104   │ 串口 Mem  数据帧           
0x105   │ 串口 Mem  完成帧                       
0x106   │ 串口      请求用户输入（Controller 暂时无入口）    
────────┼──────────────────────────────────────────────
0x200   │ TLB  load    读回被挤出的旧条目
0x201   │ TLB  valid   0 -> 1
0x202   │ TLB  valid   1 -> 0
0x203   │ TLB  权限    0 -> 1（read_only=1，只读）
0x204   │ TLB  权限    1 -> 0（read_only=0，可写）
0x205   │ TLB  写一条新映射，挤掉最老的

## 12/13 修改：蔡铭瑜
TLB模块：
1. 查找是否命中，若有效且asid和vpn都对应相等且并未想写入只读（写入信号为1，tlb最低位1表示只读）则为命中（hit=1，stop_hit = 3'b000）；否则输出三种中断：stop_hit = 3'b001对应有对应的asid和vpn但是有效位位0, stop_hit = 3'b010对应没有找到对应的asid和vpn, stop_hit = 3'b100对应有对应的asid和vpn但是写入了只读（优先级落后于valid位）
2. 对内部的条目进行修改，外部输入的w_mode = 2'b00对应不做修改, w_mode = 2'b01对应将valid位做修改，同时有可能替换ppn, w_mode = 2'b10对应对tlb最低位修改是否只读, w_mode = 2'b11对应新条目替换原有一条旧条目的位置，如果evicted为1则意味着输出的tlb_old是有效旧条目需要保存，若为0则意味着输出的旧条目是空槽，不需要保存
3. OS_SIZE（默认条目数）和TLB_SIZE（总的条目数）可被修改
ps:其中的默认条目上电时的数值被写在了模块内部，而不是由外界来修改，所以如果有要求具体的默认条目的上电数值还烦请到模块内部进行修改（line112-115）

## 12/13 修改：陈珂乐
最终Controller模块已上传，用于连接CPU、UART_RX、UART_TX模块，功能类似于原v1的packup_rx和packup_tx模块。详细接口约定、功能等见模块注释，这里对收发数据格式约定进行阐述：

一帧固定 8Byte：AA AA | CMD | D0 D1 D2 D3 | SUM8

其中双AA为帧头，CMD为命令字节，D0-D3为数据字节，SUM8为校验字节（CMD+D0+D1+D2+D3的和取低8位）

CMD约定如下：
1. CMD 的高 4bit 表示位置，低 4bit 表示指令类型，即 {位置[3:0], 类型[3:0]}
2. 接收时位置表示电脑端来源，发送时位置表示电脑端接收目标，即收发格式一致
3. 位置：0=默认程序流，2=Sys，3=IO INPUT，4=Memory
4. 类型：0=传输完成，1=启动进程，2=选择新程序，4=关机，8=数据，A=地址
5. 接收方向：Sys 只接受类型 1/2/4，IO 和默认程序流只接受 8/0，Memory 只接受 A/8/0

以下为有效指令表：
```Verilog
    assign command_valid = (command_buf == 8'h21) || (command_buf == 8'h22) ||
                           (command_buf == 8'h24) ||                            // Sys：启动、选择新程序、关机

                           (command_buf == 8'h38) || (command_buf == 8'h30) ||  // IO：数据、完成

                           (command_buf == 8'h08) || (command_buf == 8'h00) ||  // 默认程序流：数据、完成

                           (command_buf == 8'h4A) || (command_buf == 8'h48) ||
                           (command_buf == 8'h40);                              // Memory：地址、数据、完成
```

同时，模块有8个中断信号作为输出，且只拉高一拍，保存中断信号需要CPU中自行寄存。中断信号如下：
```Verilog
    output reg        irq_sys,            // INPUT 种类1：收到系统控制指令，读取 command_type 和 data_out
    output reg        irq_input_word,     // INPUT 种类2：收到一个输入 word，读取 data_out
    output reg        irq_input_done,     // INPUT 种类2：收到完成帧，表示这一轮输入结束
    output reg        irq_program_word,   // INPUT 种类3：收到一个程序 word，读取 data_out
    output reg        irq_program_done,   // INPUT 种类3：收到完成帧，表示这一轮程序传输结束
    output reg        irq_mem_addr,       // Memory：收到地址帧，data_out 就是对方发来的完整地址
    output reg        irq_mem_word,       // Memory：收到一个数据 word，读取 data_out
    output reg        irq_mem_done,       // Memory：收到完成帧，表示这一轮内存传输结束
```

对于CPU写回电脑端IO/Memory，信号优先级为：writeback_en > writeback_finish > writeback_sel[1:0]，其中finish为0时保持写入，sel的高位表示位置（IO/Memory），低位表示数据内容（地址/数据）

当finish为1时，写入完成，只检查sel高位，即CMD编码为30/40，表示连续数据流发送完成

数据的收发皆通过UART_RX和UART_TX模块进行，8N1数据格式



## 12/11 修改：陈珂乐
新建RISCV_v2分支，用于第二版本的开发。暂时不将第一版文件整体迁移，其中部分内容会产生冲突（如我新生成的MEM和原IMEM、DMEM冲突）
同时向RISCV_v2分支中上传了合并后的128KiB MEM，采用真双端，其中A端口给IF取指用，wea需常为0，禁止写入。

## 12/10 修改：陈珂乐
上传IMEM、DMEM扩容后的版本，代码中出现的地址、计数等已进行位宽匹配。同时附上xdc约束文件。
综合后布局布线，需在Tcl中输入以下命令：
```Tcl
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
```
```Tcl
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
```
以上分别为布局后优化和布线后优化。进行后可以保证当前架构时序收敛，不运行则会出现建立时间违例。
建议当前版本作为第一阶段开发后的存档，后续功能拓展，我建议新开branch进行更新，不破坏当前main分支已验证的内容。

## 12/9 修改：陈珂乐
整体代码组织优化后的完整第一版内容，包括简化串口参数后的UART桥接程序，重generate后的BRAM（防止综合器报错），优化后的top_module（将cpu单独为模块拎出），删去了packup_tx中无效的参数，以及将CLK，BAUD参数调整放至top模块。不涉及具体逻辑结构优化。

## 12/8 修改：陈珂乐
当前main分支已更新为联调后整体内容，有模块的更新，尚未把各模块更新上传至其他branch，请注意。XDC约束、桥连程序等尚未上传。
同时，当前版本存在WNS -4.385ns, TNS -463.306ns, 154个测试点失败，需要进行修复。
本次上传版本仅供回滚使用，不能上板实现。

## 12/6 一些声明: 刘成旭
这里写一些关于程序编写,编译和后续优化点的注意事项:
1.load后不建议紧跟一条使用load结果的指令,会停机一周期
2.对于结果的读出,采取读取部分dmem,把dmem划分成3块,dmem最顶端做输出,剩下的部分,栈从顶向下,程序的载入数据从底至上.
读出区大小为512word,目前从读出规则是,从地址最小端向地址最大端读取.
3.对于jump指令可以加一个跳转预测器,以提高代码出现循环指令时的执行效率
4.对于程序的结束,跳转到imem的地址最大值(1111_1111_1100)则结束

## 12/6 修改: 刘成旭
修改以下bug:1.ex级的关于冒险的mux应该在分支比较之前,同时分支比较和pc选择应该分开.
2.id级传入ex数据应该直接传入.

## 11/30 修改: 刘成旭
修改语法bug,添加冒险处理逻辑,对于load,如果有紧随load的指令使用了对应数据,会让pc停机一个周期,对于跳转指令,会直接消除两条指令,添加了一个停机信号pc_stop.目前没有扩展停机接口,等连接top后会扩展

## 11/29 修改：陈珂乐
新建UART分支（用于保存UART传输相关模块），并上传了UART_RX（接收）与UART_TX（发送）模块。未进行仿真。数据格式为8N1，BAUD暂设为1M。

暂未约定电脑端发送指令/数据的格式，后续需要设计UART处理模块，将接收的内容根据格式解包，组合为32bit后发送给IMEM和DMEM，以及从DMEM获取内存中的数据，并打包交给TX发送。建议发送帧包格式为：帧头+数据类型（指令/数据）+地址+数据+校验。暂未设计具体的格式，需要与电脑端约定一致。

## 11/28 修改：陈珂乐
补充了MA模块和load_extend子模块的注释。

## 11/28 修改：陈珂乐
修改了IF下的PC模块，加载地址最低位强制置0，用于兼容jalr指令。
新增了MA模块，包含DMEM的IP调用，以及load_extend子模块，用于处理非整字load的位扩展。DMEM额外另存Branch。当前IF、ID、MA均未仿真。
写到这里突然想起来MA的注释没写，等我写完再提交一版。

## 11/27 修改：陈珂乐
修改了ID模块，新增x0_call信号处理lui指令时ALU需要加x0的情况。各模块暂未仿真。

## 11/26 修改：陈珂乐
上传了IF、ID模块以及异步复位rst_sync模块。IMEM本作为IF的子模块，但作为IP调用，所以隔离出了IMEM Branch。以上提交的模块暂未仿真。
