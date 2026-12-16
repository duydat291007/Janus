# AI Use and Engineering Responsibility

I used Claude (Fable 5.2 and Opus 5.5) to assist with portions of the implementation and test benches.

My main design decision for Janus was to represent an entire bus conversation as a single program. A role register determines whether the chip operates as a controller, peripheral, or passive witness. This allows the same program to describe both sides of a transaction without requiring separate implementations for each role.

I was responsible for the architecture, Python reference model, SystemVerilog and Verilog building blocks, and the 9 protocol programs. I chose UART, SPI, I2C, 1-Wire, CAN, USB, SWD, LIN, and PS/2 because each presented a different engineering challenge. For example, UART required asynchronous timing, I2C introduced bidirectional signaling and clock synchronization, and CAN required arbitration and error detection. I also determined which operations needed dedicated hardware and which could be implemented through the programmable instruction set.

Before implementing each protocol, I defined what it needed to accomplish and how its behavior would be tested. I used independent reference devices and decoders to check protocol correctness and compared the Verilog execution against the Python model tick by tick across the protocol tests and 32,000 randomly generated programs.

I also wanted to establish whether the verification methods could actually catch implementation errors. Formal proofs included cover runs and deliberately introduced faults. Of the 497 mutations introduced into the hart, 459 were detected, 34 were formally proven to have no observable effect, and the remaining four do have an effect, but only in situations the tests never create. The physical layout netlist was formally proven equivalent to the Verilog.

During verification, I investigated several errors in AI-generated portions of the implementation.

- **CAN error detection:** The sender calculated its CRC using the bit sampled from the bus instead of the bit it intended to transmit. When a transmitted bit was corrupted, the sender could unknowingly incorporate that error into its own CRC. Injecting a single incorrect bit at every position showed that 47 of 82 faults went undetected.

- **Prescaler behavior:** The prescaler slowed the hart's timer while the rest of the execution logic continued running at the original clock frequency. This explained why 87 of 98 replayed harts failed differential testing.

- **Receive queue synchronization:** A byte arriving during a read from an empty receive queue could be discarded. This race condition surfaced when running the whole-chip formal verification harness in simulation.

The corrections and the tests that exposed these errors are documented in [`KILL_TEST.md`](KILL_TEST.md).

I reviewed AI-assisted code against the same acceptance criteria as the rest of the project and made the final decisions on architecture, implementation revisions, and verification.
