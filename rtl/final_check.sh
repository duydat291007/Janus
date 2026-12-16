#!/usr/bin/env bash
# All planted-bug sets and proof tasks on the current design. WSL, from rtl/.
OUT="$HOME/janus-tools/build"
bash mutate_chip.sh > "$OUT/f_chip.txt" 2>&1 &
bash mutate_rtl.sh > "$OUT/f_rtl.txt" 2>&1 &
bash mutate_proof.sh > "$OUT/f_proof.txt" 2>&1 &
bash mutate_uart.sh > "$OUT/f_uart.txt" 2>&1 &
bash mutate_spi.sh > "$OUT/f_spi.txt" 2>&1 &
bash mutate_onewire.sh > "$OUT/f_onewire.txt" 2>&1 &
bash mutate_i2c.sh > "$OUT/f_i2c.txt" 2>&1 &
wait
# The three heaviest sets run one after another: each sends several bugs to
# the solver at once, and together they would not fit in memory.
bash mutate_can.sh > "$OUT/f_can.txt" 2>&1
bash mutate_can_arb.sh > "$OUT/f_can_arb.txt" 2>&1
bash mutate_usb.sh > "$OUT/f_usb.txt" 2>&1
bash mutate_chip_ind.sh > "$OUT/f_chip_ind.txt" 2>&1
bash mutate_swd.sh > "$OUT/f_swd.txt" 2>&1
bash mutate_lin.sh > "$OUT/f_lin.txt" 2>&1
bash mutate_ps2.sh > "$OUT/f_ps2.txt" 2>&1
bash mutate_prescale.sh > "$OUT/f_prescale.txt" 2>&1
bash mutate_onewire_div.sh > "$OUT/f_onewire_div.txt" 2>&1
echo "--- chip bugs"; echo "caught $(grep -c CAUGHT "$OUT/f_chip.txt")"; grep -vE "^CAUGHT" "$OUT/f_chip.txt" | cut -c1-80
echo "--- hart bugs"; head -1 "$OUT/f_rtl.txt"; echo "caught $(grep -c CAUGHT "$OUT/f_rtl.txt")"; grep -vE "^CAUGHT|^baseline" "$OUT/f_rtl.txt" | cut -c1-80
echo "--- proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_proof.txt")"; grep -vE "^BROKE" "$OUT/f_proof.txt" | cut -c1-80
echo "--- UART proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_uart.txt")"; grep -vE "^BROKE" "$OUT/f_uart.txt" | cut -c1-80
for t in d4 d3 stuffcover cover; do
    echo "--- $t"; timeout 300 bash prove_ind.sh $t 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
done
echo "--- SPI proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_spi.txt")"; grep -vE "^BROKE" "$OUT/f_spi.txt" | cut -c1-80
echo "--- SPI proof"; timeout 900 bash prove_spi.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- SPI harness simulation"; bash sim_spi.sh 2>&1 | tail -3
echo "--- 1-Wire proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_onewire.txt")"; grep -vE "^BROKE" "$OUT/f_onewire.txt" | cut -c1-80
echo "--- 1-Wire proof"; timeout 900 bash prove_onewire.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- 1-Wire harness simulation"; bash sim_onewire.sh 2>&1 | tail -3
echo "--- 1-Wire at real timing, proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_onewire_div.txt")"; grep -vE "^BROKE" "$OUT/f_onewire_div.txt" | cut -c1-80
echo "--- 1-Wire at real timing, proof"; timeout 900 bash prove_onewire_div.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- I2C proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_i2c.txt")"; grep -vE "^BROKE" "$OUT/f_i2c.txt" | cut -c1-80
echo "--- I2C proof"; timeout 3600 bash prove_i2c.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- I2C harness simulation"; bash sim_i2c.sh 2>&1 | tail -3
echo "--- CAN proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_can.txt")"; grep -vE "^BROKE" "$OUT/f_can.txt" | cut -c1-80
echo "--- CAN proof"; timeout 7200 bash prove_can.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- CAN harness simulation"; bash sim_can.sh 2>&1 | tail -3
echo "--- CAN with two senders"; bash sim_can_arb.sh 2>&1 | tail -3
echo "--- CAN arbitration proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_can_arb.txt")"; grep -vE "^BROKE" "$OUT/f_can_arb.txt" | cut -c1-80
echo "--- CAN arbitration proof"; timeout 7200 bash prove_can_arb.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- CAN arbitration harness simulation"; bash sim_can_arb_ind.sh 2>&1 | tail -3
echo "--- USB proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_usb.txt")"; grep -vE "^BROKE" "$OUT/f_usb.txt" | cut -c1-80
echo "--- USB proof"; timeout 7200 bash prove_usb.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- USB harness simulation"; bash sim_usb.sh 2>&1 | tail -3
echo "--- chip proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_chip_ind.txt")"; grep -vE "^BROKE" "$OUT/f_chip_ind.txt" | cut -c1-80
echo "--- chip proof"; timeout 3600 bash prove_chip_ind.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- chip harness simulation"; bash sim_chip_ind.sh 2>&1 | tail -3
echo "--- hart pc_sel proof"; timeout 900 bash prove_hart_seams.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- hart pc_sel proof bugs"; bash mutate_hart_seams.sh 2>&1
echo "--- second-lane rule (expect FAIL)"; timeout 900 bash prove_hart_seams.sh lane 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- SWD proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_swd.txt")"; grep -vE "^BROKE" "$OUT/f_swd.txt" | cut -c1-80
echo "--- SWD proof"; timeout 3600 bash prove_swd.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- SWD harness simulation"; bash sim_swd.sh 2>&1 | tail -3
echo "--- LIN proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_lin.txt")"; grep -vE "^BROKE" "$OUT/f_lin.txt" | cut -c1-80
echo "--- LIN proof"; timeout 3600 bash prove_lin.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- LIN harness simulation"; bash sim_lin.sh 2>&1 | tail -3
echo "--- PS/2 proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_ps2.txt")"; grep -vE "^BROKE" "$OUT/f_ps2.txt" | cut -c1-80
echo "--- PS/2 proof"; timeout 3600 bash prove_ps2.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- PS/2 harness simulation"; bash sim_ps2.sh 2>&1 | tail -3
echo "--- prescaler proof bugs"; echo "broke $(grep -c BROKE "$OUT/f_prescale.txt")"; grep -vE "^BROKE" "$OUT/f_prescale.txt" | cut -c1-80
echo "--- prescaler proof"; timeout 1800 bash prove_prescale.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- prescaler cover"; PRESCALE_TASK=cover timeout 1800 bash prove_prescale.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- random programs on the Verilog"; bash fuzz_run.sh 4000 1 2>&1 | tail -1
echo "--- hart coverage"; bash coverage.sh "$OUT/fuzz/vec" 2>&1 | sed -n '/lines with coverage points/,$p'
echo "--- automatic hart bugs"; python3 mutate_auto.py "$OUT/fuzz/vec" 2>&1 | grep -E "^(SURVIVED|bugs)"
echo "--- hart bugs left, by equivalence proof"; python3 equiv_hart.py all 2>&1 | grep -E "UNEXPECTED|summary"
echo "--- UART proof"; timeout 2400 bash prove_uart.sh 2>&1 | grep -E "DONE" | sed 's/.*\] *//' | cut -c1-40
echo "--- UART harness simulation"; bash sim_uart.sh 2>&1 | tail -3
L="$HOME/janus-tools/build/ind"
echo "free cover reached: $(grep -cE "Reached cover" $L/lockstep_ind_cover/engine_0/logfile.txt)"
echo "stuff cover reached: $(grep -cE "Reached cover" $L/lockstep_ind_stuffcover/engine_0/logfile.txt)"
