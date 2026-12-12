# AI Use and Engineering Responsibility

I used Claude (Fable 5.2 and Opus 5.5) to write portions of this repository, including the Python reference model, the seven protocol programs, and the test benches.

I was responsible for the architectural decisions, engineering direction, and verification requirements of Janus. I chose to represent an entire bus conversation in a single program, with a role register determining whether the chip acts as a controller, peripheral, or passive witness. I selected the seven protocols (UART, SPI, I2C, 1-Wire, CAN, USB, and SWD) to exercise different aspects of the architecture, including asynchronous communication, clock synchronization, bidirectional signaling, arbitration, error detection, and timing constraints. I defined the scope of each implementation, established its acceptance criteria, and determined which behaviors belonged in hardware and which should remain programmable. Throughout development, I reviewed the generated implementations, evaluated test results, investigated discrepancies, and directed revisions until the design met the established requirements.

Regardless of authorship, every implementation had to demonstrate its correctness through independent verification. Each protocol's acceptance criteria were established before its program was written. Every protocol was tested against independent reference devices and decoders. The Verilog was replayed tick for tick against the Python model across the protocol tests and 32,000 randomly generated programs. Formal proofs required both cover runs and deliberately introduced faults that demonstrated their ability to detect incorrect behavior. Of the 497 mutations mechanically introduced into the hart, 459 were detected, 36 were shown to have no observable effect, and the remaining two required 4,096 bits following a fault to become observable. The physical layout's netlist was also formally proven equivalent to the Verilog.

These checks uncovered several genuine implementation errors in AI-generated code.

- **CAN error detection.** The sender calculated its CRC using the bit it read back from the bus instead of the bit it intended to transmit. This allowed corrupted frames to pass verification. Injecting a single incorrect bit at every position revealed that 47 of 82 faults went undetected.
- **Prescaler behavior.** The prescaler slowed only the hart's timer while the rest of the execution logic continued operating at the full clock rate. Differential replay exposed the discrepancy when 87 of 98 replayed harts failed.
- **Receive queue synchronization.** Reading an empty receive queue could inadvertently discard a byte that arrived during the read operation. Simulation of the whole-chip formal verification harness exposed this race condition.

Each issue was corrected and documented in [`KILL_TEST.md`](KILL_TEST.md), alongside the verification method that exposed it.

AI accelerated the implementation process, while I retained responsibility for the design decisions, verification methodology, interpretation of results, and final acceptance of the engineering work.
