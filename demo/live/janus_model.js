// The Janus hart model in JavaScript, line for line from janus.py (Bus and
// Hart), so the demo page can run it in a browser. check_replay.js replays
// every hart the Python tests record through this port and checks it does
// exactly what janus.py did, tick for tick.
//
// Programs come from protocols.py as JSON (export_live.py): code is a list
// of {op, args}; tokens in queues and in `choice` lists are the strings
// "STOP" and "RESTART"; null is Python's None.
(function (root) {
    "use strict";
    const WITNESS = "witness", ALL = "all";
    const SYNC_LAG = 2, ONES = 16, INIT1 = 32, MAX_VIOLATIONS = 255;
    const isToken = (x) => x === "STOP" || x === "RESTART";

    class Bus {
        constructor(pins, pull = 1) {
            this.pins = pins;
            this.pull = pull;
            this.agents = [];
            this.trace = [];
            this.wire = {};
            for (const [p, od] of Object.entries(pins)) this.wire[p] = od ? 1 : pull;
            this.contentions = 0;
        }
        add(...agents) { this.agents.push(...agents); }
        _resolve() {
            for (const [pin, od] of Object.entries(this.pins)) {
                const drives = [];
                for (const a of this.agents) {
                    const v = a.out[pin];
                    if (v !== null && v !== undefined) drives.push(v);
                }
                if (od) this.wire[pin] = drives.includes(0) ? 0 : 1;
                else {
                    if (new Set(drives).size > 1) this.contentions += 1;
                    this.wire[pin] = drives.length ? drives[0] : this.pull;
                }
            }
        }
        tick() {
            this._resolve();
            this.trace.push(Object.assign({}, this.wire));
            for (const a of this.agents) a.tick();
        }
        run(ticks) { for (let i = 0; i < ticks; i++) this.tick(); }
    }

    function* wait(n) { for (let i = 0; i < n; i++) yield; }

    class Hart {
        // fault: this hart is an adversary. It drives the wrong level for the
        // timed bit it owns with this number, counting from 0, once.
        constructor(prog, role, bus, addr = null, tx = [], fault = null) {
            this.prog = prog;
            this.base_role = role;
            this.role = role;
            this.fault = fault;
            this.owned = 0;
            this.bus = bus;
            this.addr = addr;
            this.out = {};
            this.tx_q = tx.slice();
            this.rx_q = [];
            this.seen = [];
            this.tx = 0; this.rx = [0, 0]; this.last = 0; this.count = 0;
            this.keep = 0;
            this.partial = 0; this.violations = 0; this.arb_lost = false;
            this.k = 0;
            this.held = {};
            this.now = 0; this.edge = 0; this.dwell = 1;
            this.last_fall = -1e9;
            this.crc = 0; this.run_len = 0; this.run_val = null;
            this.cfg = {msb: false, resync: null, stuff: 0, poly: 0, width: 0, on_error: null,
                        lose_to: WITNESS, clk: null, clk_owner: null, cpol: 0, cpha: 0,
                        lane2: null, div: 0, pair: null, nrzi: false, resid: 0, on_break: null,
                        xor: 0};
            this.s1 = Object.assign({}, bus.wire);
            this.pin = Object.assign({}, bus.wire);
            this.armed = Object.assign({}, bus.wire);
            this.pc = 0;                 // the instruction under way, for the page
            this.gen = this._run(0);
        }

        tick() {
            const prev = this.pin;
            this.pin = this.s1;
            this.s1 = Object.assign({}, this.bus.wire);
            this.now += 1;
            const watched = this.cfg.resync;
            if (watched && prev[watched] === 1 && this.pin[watched] === 0) this.last_fall = this.now;
            for (const [[edgePin, to], level, go] of this.prog.traps) {
                const fired = prev[edgePin] !== to && this.pin[edgePin] === to;
                if (fired && (level === null || this.pin[level[0]] === level[1])) {
                    this._fire(go);
                    break;
                }
            }
            this.prog.holds.forEach(([pin, val, ticks, go], i) => {
                // Not held while this hart pulls the line away itself: it sees
                // its own drive two ticks late. An open-drain 1 is a release.
                const drive = this.out[pin];
                const pulling = drive !== null && drive !== undefined && drive !== val
                    && !(this.prog.pins[pin] && drive === 1);
                const held = this.pin[pin] === val && !pulling ? (this.held[i] || 0) + 1 : 0;
                this.held[i] = held;
                if (held === ticks) this._fire(go);
            });
            this.gen.next();
        }

        _violate() { this.violations = Math.min(this.violations + 1, MAX_VIOLATIONS); }

        _fire(go) {
            if (this.partial) this._violate();   // a frame ended mid-byte
            this.partial = 0;
            this.role = this.base_role;
            this.edge = this.now;
            this.keep = 0;                     // a kept byte cut off here stays queued
            this.armed = Object.assign({}, this.pin);
            this.gen = this._run(this.prog.labels[go]);
        }

        _mine(party) {
            if (party === ALL) return this.role !== WITNESS;
            return this.role === party;
        }

        _drive(pin, val) { this.out[pin] = val; }

        // Open-drain: a released line may be held low by someone else.
        *_settled(pin, val) {
            if (this.prog.pins[pin]) while (this.pin[pin] !== val) yield;
        }

        *_run(pc) {
            const code = this.prog.code, labels = this.prog.labels;
            while (true) {
                yield;                         // instruction fetch
                const ins = code[pc];
                this.pc = pc;
                pc += 1;
                const a = ins.args;
                switch (ins.op) {
                    case "bits":
                        yield* this._bits(a.pin, a.owner, a.n, a.src, a.dwell, a.sync, a.clocked,
                                          a.stream, a.free, a.brk, a.keep);
                        break;
                    case "claim":
                        yield* this._claim(a.party, a.pin, a.otherwise);
                        break;
                    default: {
                        const target = this["_" + ins.op](a);
                        if (target !== null && target !== undefined) pc = labels[target];
                    }
                }
            }
        }

        // Instant instructions

        _set(a) { if (this._mine(a.owner)) this._drive(a.pin, a.val); }

        _load(a) {
            if (this._mine(a.party)) {
                this.keep = 0;
                if (a.imm !== null && a.imm !== undefined) this.tx = a.imm;
                else if (a.keep && this.tx_q.length) { this.tx = this.tx_q[0]; this.keep = 8; }
                else this.tx = this.tx_q.length ? this.tx_q.shift() : 0xFF;
            }
        }

        _store(a) {
            if (this._mine(a.party)) this.rx_q.push(this.rx[a.lane]);
            else if (this.role === WITNESS) this.seen.push(this.rx[a.lane]);
        }

        _branch(a) {
            let taken;
            if (a.cond === "loop") {
                if (this.count) this.count -= 1;   // a counter at 0 stays there
                taken = this.count > 0;
            } else if (a.cond === "crc_bad") {
                taken = this.crc !== this.cfg.resid;
                if (taken) this._violate();
            } else {
                taken = {always: true, last0: this.last === 0, last1: this.last === 1,
                         count0: this.count === 0}[a.cond];
            }
            return taken ? a.label : null;
        }

        _choice(a) {
            if (!this._mine(a.party)) return null;
            const head = this.tx_q.length ? this.tx_q[0] : null;
            if (a.on.includes(head)) {
                if (isToken(head)) this.tx_q.shift();
                return a.label;
            }
            return null;
        }

        _match(a) {
            if (this._mine(a.party) && (this.rx[0] >> a.shift) !== this.addr) this.role = WITNESS;
        }

        _counter(a) {
            this.count = a.n !== null && a.n !== undefined ? a.n : Math.min(this.rx[0] & a.mask, a.cap);
        }

        _mode(fields) {
            Object.assign(this.cfg, fields);
            if (fields.stuff) { this.run_len = 0; this.run_val = null; }
            if (fields.stuff || "width" in fields) {
                const width = this.cfg.width;
                this.crc = width & INIT1 ? (2 ** (width & 31)) - 1 : 0;
            }
        }

        // Timed instructions

        *_claim(party, pin, otherwise) {
            const eligible = this.base_role === party;
            while (!(eligible && this.tx_q.length) && this.pin[pin] === 1) yield;
            if (eligible && otherwise !== null && otherwise !== undefined) {
                const sending = this.tx_q.length && this.pin[pin] === 1;
                this.role = sending ? party : otherwise;
            }
        }

        *_bits(pin, owner, n, src, dwell, sync, clocked, stream, free, brk, keep) {
            if (clocked) {
                yield* this._clocked_bits(pin, owner, n, dwell, stream, keep);
                return;
            }
            for (let k = 0; k < n; k++) {
                this.partial = this.k = k;
                if (brk) yield* this._timed_bit(pin, owner, 0, dwell, sync, free, null, true);
                else yield* this._coded_bit(pin, owner, src, dwell, sync, free);
            }
            this.partial = 0;
        }

        // One shifter

        _next_bit(src) {
            if (src === "tx") {
                let val;
                if (this.cfg.msb) { val = (this.tx >> 7) & 1; this.tx = (this.tx << 1) & 0xFF; }
                else { val = this.tx & 1; this.tx = this.tx >> 1; }
                if (this.keep) {
                    this.keep -= 1;
                    if (!this.keep && this.tx_q.length) this.tx_q.shift();   // its last bit is out
                }
                return val;
            }
            if (src === "crc") {
                const top = Math.floor(this.crc / 2 ** ((this.cfg.width & 31) - 1));
                return (top ^ (this.cfg.xor >> this.k)) & 1;
            }
            return src;
        }

        _shift_in(lane, seen) {
            this.last = seen;
            if (this.cfg.msb) this.rx[lane] = ((this.rx[lane] << 1) | seen) & 0xFF;
            else this.rx[lane] = (this.rx[lane] >> 1) | (seen << 7);
        }

        _lose(pin, also = null) {
            this.role = this.cfg.lose_to;
            this.arb_lost = true;
            this.tx_q.length = 0;
            this.keep = 0;
            this._put(pin, null);
            if (also) this._drive(also, null);
        }

        // Timebase bits

        // A listener re-aligns its bit timing on a nearby falling edge.
        _resync(val) {
            if (val === null && Math.abs(this.last_fall - this.edge) <= Math.floor(this.dwell / 4))
                this.edge = this.last_fall;
        }

        // Wait for the line to change to val. Anything this hart still drives
        // is held to the edge. The detected change sets the bit edge.
        *_sync_bit(pin, val) {
            while (true) {
                if (this.now >= this.edge) this._put(pin, null);
                const level = this.pin[pin];
                if (level === val && this.armed[pin] !== val) break;
                if (level !== val) this.armed[pin] = level;
                yield;
            }
            this.edge = this.now - SYNC_LAG;
        }

        _check(src, seen) { if ((src === 0 || src === 1) && seen !== src) this._violate(); }

        // Drive or release a timed bit's pin and, with a pair, its complement.
        // A break drives both low.
        _put(pin, level, brk = false) {
            this._drive(pin, level);
            const pair = this.cfg.pair;
            if (pair) this._drive(pair, level === null || brk ? level : 1 - level);
        }

        *_timed_bit(pin, owner, src, dwell, sync, free = false, data = null, brk = false) {
            const mine = this._mine(owner);
            let faulty = false;
            const nrzi = this.cfg.nrzi && !brk;
            const pair = this.cfg.pair;
            this.dwell = dwell;
            const val = mine ? this._next_bit(src) : null;
            let level = val;
            if (sync && !mine) {
                // Under NRZI the awaited change is away from the level last sampled.
                yield* this._sync_bit(pin, nrzi ? 1 - this.armed[pin] : src);
            } else {
                // A bit that follows another of this instruction, or a stuff bit,
                // starts on the tick after the one before it ended at the soonest.
                if ((this.k > 0 || data !== null) && this.now >= this.edge) yield;
                while (this.now < this.edge) { this._resync(val); yield; }
                if (this.now > this.edge) this.edge = this.now;   // idle or late: this bit sets the timing
                if (mine) {
                    if (nrzi) level = this.pin[pin] ^ 1 ^ val;   // a 1 keeps the line level, a 0 changes it
                    if (this.fault !== null) {
                        if (this.owned === this.fault) {   // the adversary's one wrong bit
                            level = 1 - level; this.fault = null; faulty = true;
                        }
                        this.owned += 1;
                    }
                    this._put(pin, level, brk);
                }
            }
            while (this.now < this.edge + Math.floor(dwell / 2)) {
                this._resync(val);
                if (!mine) this._put(pin, null);
                yield;
            }
            if (!mine) this._put(pin, null);
            const raw = this.pin[pin];
            const seen = nrzi ? (raw === this.armed[pin] ? 1 : 0) : raw;
            const broke = raw === 0 && (!pair || this.pin[pair] === 0);
            this.armed = Object.assign({}, this.pin);
            this.edge += dwell;
            if (pair && broke && !mine && !brk && this.cfg.on_break !== null) {
                if (this.partial) this._violate();   // the break cut a byte short
                this.partial = 0;
                this.gen = this._run(this.prog.labels[this.cfg.on_break]);
                yield;                             // this generator is abandoned here
            }
            if (src === "tx" || src === "crc") this._shift_in(0, seen);
            const isData = data !== null ? data : (src === "tx" || src === "crc");
            if (!mine) {
                if (brk) { if (!free && !broke) this._violate(); }
                else if (!free) this._check(src, seen);
            } else if (isData) {
                if (this.cfg.lose_to && val === 1 && seen === 0 && !faulty) this._lose(pin);
            } else {
                yield* this._settled(pin, level);
            }
            // The coder follows the bit an owner meant to send, not its readback.
            return mine && this._mine(owner) ? val : seen;
        }

        *_coded_bit(pin, owner, src, dwell, sync, free) {
            const seen = yield* this._timed_bit(pin, owner, src, dwell, sync, free);
            const stuff = this.cfg.stuff;
            if (!stuff) return;
            const width = this.cfg.width & 31;
            const feedback = seen ^ (Math.floor(this.crc / 2 ** (width - 1)) & 1);
            this.crc = (this.crc * 2) % (2 ** width);
            if (feedback) this.crc ^= this.cfg.poly;
            this.run_len = seen === this.run_val ? (this.run_len + 1) & 15 : 1;   // 4 bits, wraps
            this.run_val = seen;
            if (this.run_len === (stuff & 15) && (seen || !(stuff & ONES))) {
                const extra = yield* this._timed_bit(pin, owner, 1 - seen, dwell, false, false, true);
                if (extra === seen) {
                    this._violate();
                    this.partial = 0;
                    this.gen = this._run(this.prog.labels[this.cfg.on_error]);
                    yield;                         // this generator is abandoned here
                }
                this.run_val = extra;
                this.run_len = 1;
            }
        }

        // Clocked bits

        _lanes_out(lanes) {
            for (const [pin, owner] of lanes)
                this._drive(pin, this._mine(owner) ? this._next_bit("tx") : null);
        }

        _sample(clk, lanes) {
            lanes.forEach(([pin, owner], i) => {
                const seen = this.pin[pin];
                this._shift_in(i, seen);
                const lost = this.out[pin] === 1 && seen === 0;
                if (lost && this._mine(owner) && this.prog.pins[pin]) this._lose(pin, clk);
            });
        }

        *_clock(clk, owner, level, half) {
            if (this._mine(owner)) {
                yield* wait(half - 1);
                this._drive(clk, level);
                yield* this._settled(clk, level);
            } else {
                this._drive(clk, null);
                while (this.pin[clk] !== level) yield;
            }
        }

        _store_incoming(lanes) {
            let stored = null;   // the receive queue takes one byte a store
            lanes.forEach(([pin, owner], i) => {
                if (this._mine(owner)) return;
                if (this.role === WITNESS) this.seen.push(this.rx[i]);
                else stored = this.rx[i];
            });
            if (stored !== null) this.rx_q.push(stored);
        }

        _refill(lanes, keep) {
            if (lanes.some(([pin, owner]) => this._mine(owner))) {
                this.keep = 0;
                if (keep && this.tx_q.length) { this.tx = this.tx_q[0]; this.keep = 8; }
                else this.tx = this.tx_q.length ? this.tx_q.shift() : 0xFF;
            }
        }

        *_clocked_bits(pin, owner, n, half, stream, keep) {
            const cfg = this.cfg;
            const clk = cfg.clk, clkOwner = cfg.clk_owner, cpha = cfg.cpha;
            const active = 1 - cfg.cpol, idle = cfg.cpol;
            const lanes = [[pin, owner]].concat(cfg.lane2 ? [cfg.lane2] : []);
            while (this._mine(clkOwner) && this.now < this.edge) yield;   // everyone else follows the clock
            while (true) {
                for (let k = 0; k < n; k++) {
                    this.partial = k;
                    if (cpha === 0) {
                        this._lanes_out(lanes);
                        yield* this._clock(clk, clkOwner, active, half);
                        this._sample(clk, lanes);
                        yield* this._clock(clk, clkOwner, idle, half);
                    } else {
                        yield* this._clock(clk, clkOwner, active, half);
                        this._lanes_out(lanes);
                        yield* this._clock(clk, clkOwner, idle, half);
                        this._sample(clk, lanes);
                    }
                    this.armed = Object.assign({}, this.pin);
                    yield;                         // data never changes on the clock edge's tick
                }
                this.partial = 0;
                if (!stream) return;
                this._store_incoming(lanes);
                if (this._mine(clkOwner) && !this.tx_q.length) return;
                this._refill(lanes, keep);
            }
        }
    }

    const api = {Bus, Hart, WITNESS, ALL, SYNC_LAG, ONES, INIT1, MAX_VIOLATIONS};
    if (typeof module !== "undefined" && module.exports) module.exports = api;
    else root.JanusModel = api;
})(typeof window !== "undefined" ? window : globalThis);
