# AI Use and Engineering Responsibility
For the engineering work, I used Claude (Fable 5.2 and Opus 5.5) only to develop the Python reference model and parts of the testbench. I designed the Janus architecture, wrote the SystemVerilog and Verilog building blocks, and implemented all nine protocol programs. I wrote the rest of the testbench, reviewed the AI-assisted code, and ran the verification checks.


**Design decisions**

I designed Janus so that one program describes an entire bus transaction. A role register determines whether the chip initiates the exchange as a controller, responds as a peripheral, or observes the bus as a passive witness. This lets me describe both sides of the transaction once and change roles without rewriting the program.

I chose UART, SPI, I2C, 1-Wire, CAN, USB, SWD, LIN, and PS/2 to exercise different aspects of the design. UART required precise asynchronous timing, I2C required bidirectional signaling and clock synchronization, and CAN required arbitration and error detection. For each protocol, I decided which operations needed dedicated hardware and which I could implement with the programmable instruction set.

I implemented LIN and PS/2 after freezing the hardware design for tapeout. Both ran without any changes to the RTL, which showed that the existing instruction set could support two new protocols.


**Verification against the specification**

Before implementing each protocol, I defined the expected behavior and how I would test it. I checked bus traffic against independent reference devices and decoders because the RTL and Python model could share the same misunderstanding of a protocol. I also compared Verilog execution with the Python model tick by tick across the protocol tests and 32,000 randomly generated programs.

I formally verified each of the nine protocol programs with three harts running simultaneously, one for each role. I also verified the surrounding chip logic, including the host interface, program memory, registers, and queues.

I used cover runs to confirm that the scenarios under test were reachable. I then introduced faults deliberately to see whether the checks would catch them. Of the 497 mutations I introduced into the hart, the tests detected 459. I formally proved that 34 had no observable effect. The remaining four changed behavior under conditions the tests never exercised.

After physical layout, I formally proved that the resulting netlist was equivalent to the Verilog RTL.


**Hardware testing**

I implemented Janus on a Digilent Basys 3 FPGA. I loaded a program over USB-UART and read it back word for word. I then verified that two harts could exchange the message “Janus” over UART, both internally and through a physical FPGA pin.


**Errors I found and fixed**
- **CAN error detection:** I injected a single incorrect bit at each of 82 positions. The original implementation missed 47 of those faults because the sender computed its CRC from the bit it sampled on the bus instead of the bit it intended to transmit. A corrupted bit could therefore become part of the sender’s own CRC calculation. After the fix, the test detected all 82 faults.
- **Prescaler timing:** When 87 of 98 replayed harts failed differential testing, I traced the failures to the prescaler. It slowed the hart’s timer while the rest of the execution logic continued at the original clock frequency.
- **Receive queue synchronization:** Simulating the whole-chip formal verification harness exposed a race condition. If a byte arrived while the host was reading an empty receive queue, the queue could discard the incoming byte.

I documented the tests that exposed these errors and the fixes I made in KILL_TEST.md.
