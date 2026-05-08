// Engine_Yarn.sc
// yarn v1.3 — live-buffer granular sampler with glitch surfaces
// and per-bobbin tilt EQ.

Engine_Yarn : CroneEngine {
    classvar <numBobbins = 6;
    classvar <bufDur = 30;

    var <buf;
    var <recSynth, <ampSynth, <crushSynth;
    var <grainGroup, <grainSynths;
    var <ampBus, <recPhaseBus;

    *new { arg context, doneCallback;
        ^super.new(context, doneCallback);
    }

    alloc {
        var server = context.server;

        buf = Buffer.alloc(server, bufDur * server.sampleRate, 1);

        ampBus      = Bus.control(server, 1);
        recPhaseBus = Bus.control(server, 1);

        // ----------------- recorder -----------------
        SynthDef(\yarn_rec, {
            arg buf, in_bus, rec_lvl=1.0, rec_on=1, phase_bus;
            var in   = In.ar(in_bus, 2);
            var mono = Mix.new(in) * 0.5 * rec_lvl;
            var phase = Phasor.ar(0, BufRateScale.kr(buf) * rec_on, 0, BufFrames.kr(buf));
            RecordBuf.ar(mono, buf, run: rec_on, loop: 1);
            Out.kr(phase_bus, A2K.kr(phase) / BufFrames.kr(buf));
        }).add;

        // ----------------- amp tracker (for screen meter) -----------------
        SynthDef(\yarn_amp, {
            arg in_bus, amp_bus;
            var in = Mix.new(In.ar(in_bus, 2));
            Out.kr(amp_bus, Amplitude.kr(in, 0.05, 0.5));
        }).add;

        // ----------------- continuous grain stream -----------------
        SynthDef(\yarn_grain, {
            arg buf, out_bus,
                position=0.5, position_jit=0,
                rate=1, rate_jit=0,
                size=0.1, size_jit=0,
                density=10,
                pan=0, pan_jit=0,
                reverse=0, stutter=0,
                tilt=0,
                level=0;
            var trig       = Impulse.kr(density.max(0.1));
            // position: with stutter probability, jump to a random buffer point
            var posSmooth  = (position + (TRand.kr(-1, 1, trig) * position_jit)).clip(0, 1);
            var posRandom  = TRand.kr(0, 1, trig);
            var doStutter  = TRand.kr(0, 1, trig) < stutter;
            var pos        = Select.kr(doStutter, [posSmooth, posRandom]);
            // rate: jitter + per-grain reverse probability
            var rateBase   = rate + (TRand.kr(-1, 1, trig) * rate_jit);
            var doReverse  = TRand.kr(0, 1, trig) < reverse;
            var rateSign   = (doReverse * -2) + 1;          // 1 or -1
            var rateNow    = rateBase * rateSign;
            // size jitter (1ms floor)
            var sizeNow    = (size * (1 + (TRand.kr(-0.5, 0.5, trig) * size_jit))).max(0.001);
            // pan jitter
            var panNow     = (pan + (TRand.kr(-1, 1, trig) * pan_jit)).clip(-1, 1);
            var grain      = GrainBuf.ar(2, trig, sizeNow, buf, rateNow, pos, 2, panNow);
            // tilt EQ: shelves around 1.2k. tilt > 0 brightens, tilt < 0 darkens.
            var tiltLag    = Lag.kr(tilt, 0.05);
            var hi         = BHiShelf.ar(grain, 1200, 1.0, tiltLag * 6);
            var filtered   = BLowShelf.ar(hi,   1200, 1.0, tiltLag.neg * 6);
            var lvl        = Lag.kr(level, 0.1);
            Out.ar(out_bus, filtered * lvl);
        }).add;

        // ----------------- one-shot stitch grain -----------------
        SynthDef(\yarn_stitch, {
            arg buf, out_bus, position=0.5, rate=1, size=0.1, pan=0, level=0.5;
            var grain = GrainBuf.ar(2, Impulse.kr(0), size, buf, rate, position.clip(0, 1), 2, pan);
            var env   = EnvGen.kr(Env([0,1,1,0], [0.002, size+0.05, 0.002]), doneAction: 2);
            Out.ar(out_bus, grain * level * env);
        }).add;

        // ----------------- master crush (bit-reduce + decimate, in-place) -----------------
        // Squared curve on bits/sr so low knob values stay subtle; linear mix.
        SynthDef(\yarn_crush, {
            arg out_bus, crush=0;
            var sig     = In.ar(out_bus, 2);
            var c       = Lag.kr(crush, 0.05);
            var c2      = c * c;
            var bits    = LinLin.kr(c2, 0, 1, 16, 4);
            var srRate  = LinLin.kr(c2, 0, 1, SampleRate.ir, SampleRate.ir / 8);
            var crushed = Decimator.ar(sig, srRate, bits);
            var mixed   = (sig * (1 - c)) + (crushed * c);
            ReplaceOut.ar(out_bus, mixed);
        }).add;

        server.sync;

        // ----------------- start recorder + amp tracker -----------------
        recSynth = Synth.head(context.xg, \yarn_rec, [
            \buf, buf,
            \in_bus, context.in_b[0].index,
            \phase_bus, recPhaseBus,
        ]);

        ampSynth = Synth.head(context.xg, \yarn_amp, [
            \in_bus, context.in_b[0].index,
            \amp_bus, ampBus,
        ]);

        // ----------------- bobbin grain group -----------------
        grainGroup = Group.tail(context.xg);
        grainSynths = Array.fill(numBobbins, { |i|
            Synth(\yarn_grain, [
                \buf, buf,
                \out_bus, context.out_b.index,
                \level, 0,
            ], grainGroup);
        });

        // ----------------- crush at tail (runs after grains) -----------------
        crushSynth = Synth.tail(context.xg, \yarn_crush, [
            \out_bus, context.out_b.index,
        ]);

        // ----------------- polls -----------------
        this.addPoll(\amp_in,    { ampBus.getSynchronous });
        this.addPoll(\rec_phase, { recPhaseBus.getSynchronous });

        // ----------------- per-bobbin commands -----------------
        this.addCommand("bobbin_position",     "if", { |msg| grainSynths[msg[1]-1].set(\position,     msg[2]); });
        this.addCommand("bobbin_position_jit", "if", { |msg| grainSynths[msg[1]-1].set(\position_jit, msg[2]); });
        this.addCommand("bobbin_rate",         "if", { |msg| grainSynths[msg[1]-1].set(\rate,         msg[2]); });
        this.addCommand("bobbin_rate_jit",     "if", { |msg| grainSynths[msg[1]-1].set(\rate_jit,     msg[2]); });
        this.addCommand("bobbin_size",         "if", { |msg| grainSynths[msg[1]-1].set(\size,         msg[2]); });
        this.addCommand("bobbin_size_jit",     "if", { |msg| grainSynths[msg[1]-1].set(\size_jit,     msg[2]); });
        this.addCommand("bobbin_density",      "if", { |msg| grainSynths[msg[1]-1].set(\density,      msg[2]); });
        this.addCommand("bobbin_pan",          "if", { |msg| grainSynths[msg[1]-1].set(\pan,          msg[2]); });
        this.addCommand("bobbin_pan_jit",      "if", { |msg| grainSynths[msg[1]-1].set(\pan_jit,      msg[2]); });
        this.addCommand("bobbin_reverse",      "if", { |msg| grainSynths[msg[1]-1].set(\reverse,      msg[2]); });
        this.addCommand("bobbin_stutter",      "if", { |msg| grainSynths[msg[1]-1].set(\stutter,      msg[2]); });
        this.addCommand("bobbin_tilt",         "if", { |msg| grainSynths[msg[1]-1].set(\tilt,         msg[2]); });
        this.addCommand("bobbin_level",        "if", { |msg| grainSynths[msg[1]-1].set(\level,        msg[2]); });

        // ----------------- one-shot stitch -----------------
        this.addCommand("stitch", "ffff", { |msg|
            Synth(\yarn_stitch, [
                \buf,      buf,
                \out_bus,  context.out_b.index,
                \position, msg[1],
                \rate,     msg[2],
                \size,     msg[3],
                \pan,      msg[4],
            ], grainGroup);
        });

        // ----------------- recorder + crush controls -----------------
        this.addCommand("freeze",       "i", { |msg| recSynth.set(\rec_on, 1 - msg[1]); });
        this.addCommand("record_level", "f", { |msg| recSynth.set(\rec_lvl, msg[1]); });
        this.addCommand("crush",        "f", { |msg| crushSynth.set(\crush, msg[1]); });
    }

    free {
        recSynth.free;
        ampSynth.free;
        crushSynth.free;
        grainSynths.do(_.free);
        grainGroup.free;
        buf.free;
        ampBus.free;
        recPhaseBus.free;
    }
}
