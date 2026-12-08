# RLE 解码器(可综合 Verilog)

显示行游程解码器:输入 `(color, len)` 段流,正常段**每拍输出一个像素**;
末段长度越界(行剩余像素 < 段长)时**报错并立即停止当前行**,下一行重新同步,
残余颜色一个像素也不输出。

## 接口

```
            ┌─────────────┐
 seg_valid ─►│             │─► pix_valid   像素输出(可停顿)
 seg_ready ◄─┤ rle_decoder │◄─ pix_ready
 seg_color ─►│             │─► pix_color
 seg_len   ─►│             │─► line_active
 line_start─►│             │─► line_done    行恰好填满,1 拍脉冲
            │             │─► err_overflow 段越界中止,1 拍脉冲
            └─────────────┘
```

参数:`COLOR_W`(色深)、`LEN_W`(段长位宽,必须能表示 > `PIX_PER_LINE`
的值,否则越界无法表达)、`PIX_PER_LINE`(每行像素数)。

## 语义

- **行同步**:`line_start` 脉冲开启一行;发满 `PIX_PER_LINE` 个像素后
  `line_done` 脉冲,等待下一个 `line_start`。行有效期间忽略 `line_start`。
- **越界**:段在提升为当前段时与行内剩余像素比较,`len > 剩余` →
  `err_overflow` 脉冲,当前行立即中止,**越界段整体丢弃**(残余颜色不输出,
  也不带入下一行)。下一行 `line_start` 后干净地重新开始。
- **零长度段**:在接收沿直接吞掉——不占存储、不出像素、不阻塞流。
- **停顿**:`pix_ready` 拉低时输出保持不变;输入侧在等待槽满时反压。
- **存储**:只有**当前段**(颜色+剩余计数)与**一段等待**(颜色+长度)两级,
  无其他缓冲。等待段可跨行保留(如 B 组波形所示)。
- **无锁存器**:单一时钟进程 + 纯连续赋值;Yosys 断言零 latch。

不变式:`1 ≤ cur_rem ≤ 行内剩余`,因此行尾像素必然恰好是当前段的最后一个
像素,行完成与段耗尽天然对齐(恰好填满不报错,`len == 剩余` 合法)。

## 验证

```
make sim     # iverilog 自检仿真(4 组场景)
make synth   # yosys 综合 + 零锁存器断言 + check
make waves   # 从 VCD 渲染四组 ASCII 波形表
```

自检 testbench(`tb/tb_rle_decoder.v`)覆盖四组场景,每组都经波形复查:

| 组 | 场景 | 关键检查 |
|----|------|---------|
| A | 恰好填满 | 3+4+1=8、单段 8=8;连续 8 拍无气泡;`line_done`,无误报 |
| B | 停顿 | `pix_ready` 停顿时颜色/计数冻结;双槽满时输入反压;等待段跨行保留 |
| C | 零长度段 | 接收沿吞掉,不占槽、无像素、无误报;后续段正常接续 |
| D | 越界 | 剩 2 要 3 → `err_overflow`,行中止,0xbb 零输出;超长段(20>8)立即报错;下一行重同步无残余颜色 |

最近一次运行:`TEST PASSED: 62 pixels, 7 lines done, 2 overrun errors`。

综合结果(Yosys 0.23,默认参数):304 单元,51 个 DFF,0 latch,
`check -assert` 干净。

## 文件

- `rtl/rle_decoder.v` — DUT(纯 Verilog-2001,可综合)
- `tb/tb_rle_decoder.v` — 自检 testbench(VCD 输出到 `build/`)
- `scripts/vcd_ascii.py` — VCD → 周期对齐 ASCII 波形表
