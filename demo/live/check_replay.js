// Check the JavaScript port against janus.py: replay every hart the Python
// tests recorded (export_live.py --replay DIR) through janus_model.js, feeding
// it the wires the Python hart saw, and compare what it does after every
// tick: its drive on each pin, violations, role, arbitration flag and the
// count of bytes stored and logged; and at the end the bytes themselves.
//
// Run: node demo/live/check_replay.js DIR
"use strict";
const fs = require("fs");
const path = require("path");
const readline = require("readline");
const {Hart} = require("./janus_model.js");

const norm = (v) => (v === undefined ? null : v);

async function main() {
    const file = path.join(process.argv[2], "harts.jsonl");
    const rl = readline.createInterface({input: fs.createReadStream(file)});
    let harts = 0, ticks = 0, bad = 0;
    for await (const line of rl) {
        const rec = JSON.parse(line);
        harts += 1;
        const bus = {wire: Object.assign({}, rec.wire0)};
        const hart = new Hart(rec.prog, rec.role, bus, rec.addr, rec.tx, rec.fault);
        let fail = null;
        rec.ticks.forEach((row, t) => {
            if (fail) return;
            if (row.q) hart.tx_q = row.q.slice();
            bus.wire = Object.assign({}, row.w);
            hart.tick();
            ticks += 1;
            for (const pin of Object.keys(rec.prog.pins)) {
                if (norm(hart.out[pin]) !== norm(row.o[pin]))
                    fail = `tick ${t}: ${pin} driven ${norm(hart.out[pin])}, Python ${norm(row.o[pin])}`;
            }
            if (!fail && hart.violations !== row.v) fail = `tick ${t}: violations ${hart.violations}, Python ${row.v}`;
            if (!fail && hart.role !== row.r) fail = `tick ${t}: role ${hart.role}, Python ${row.r}`;
            if (!fail && hart.arb_lost !== row.a) fail = `tick ${t}: arbitration ${hart.arb_lost}, Python ${row.a}`;
            if (!fail && hart.rx_q.length !== row.n) fail = `tick ${t}: stored ${hart.rx_q.length}, Python ${row.n}`;
            if (!fail && hart.seen.length !== row.s) fail = `tick ${t}: logged ${hart.seen.length}, Python ${row.s}`;
        });
        if (!fail && JSON.stringify(hart.rx_q) !== JSON.stringify(rec.rx)) fail = `stored ${hart.rx_q}, Python ${rec.rx}`;
        if (!fail && JSON.stringify(hart.seen) !== JSON.stringify(rec.seen)) fail = `logged ${hart.seen}, Python ${rec.seen}`;
        if (fail) {
            bad += 1;
            if (bad <= 8) console.log(`MISMATCH ${rec.case} ${rec.prog.name} ${rec.role}: ${fail}`);
        }
    }
    console.log(`replay: ${harts} harts, ${ticks} ticks, ${bad} mismatched`);
    process.exit(bad === 0 && harts > 0 ? 0 : 1);
}
main();
