package benchmark_test

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

import "../../apps/server"
import "../../core/nettrace"
import netlab "../netlab"

// How long a tick of capture the flag takes the server and a client, by the clock: the match of
// cpu_cost_test.odin and the same parts of it, at the processor's own pace. Left out unless asked for:
// scripts/netlab-time.py builds it, plays it many times over and says what came of it.

NETLAB_TIME :: #config(NETLAB_TIME, false)

// The clock, running or not.
@(private = "file")
Watch :: struct {
	running: bool,
	began:   time.Tick,
	spent:   time.Duration,
}
@(private = "file")
watch: Watch // the one test's here; the lab's hook is handed nothing

@(private = "file")
watch_toggle :: proc "c" () {
	now := time.tick_now()
	if watch.running do watch.spent += time.tick_diff(watch.began, now)
	watch.running = !watch.running
	watch.began = now
}

// What was on it, and back to none.
@(private = "file")
watch_take :: proc() -> i64 {
	defer watch.spent = 0
	return i64(watch.spent)
}

@(test)
time_ctf :: proc(t: ^testing.T) {
	if !NETLAB_TIME do return
	context.allocator = runtime.heap_allocator() // as the programs have it, not the test runner's own
	lab := ctf_open(t, watch_toggle)
	defer netlab.lab_close(lab)
	if t.error_count > 0 do return
	played := ctf_played(lab)
	took := strings.builder_make()
	defer strings.builder_destroy(&took)
	watch = {} // it ran for nothing so far
	for _ in 0 ..< CTF_TICKS {
		nettrace.fake_net_step(&lab.net)
		watch_toggle()
		server.server_pump(lab.sv, server.TICK_SECONDS)
		watch_toggle()
		fmt.sbprintf(&took, "tick: %d", watch_take())
		for c in lab.clients {
			watch_toggle()
			netlab.client_tick(c)
			watch_toggle()
			fmt.sbprintf(&took, " %d", watch_take())
		}
		fmt.sbprintln(&took)
		ctf_see(&played, lab)
		free_all(context.temp_allocator)
	}
	// read by the script: the server's nanoseconds and each client's, a tick a line
	fmt.print(strings.to_string(took))
	ctf_say(&played, lab, "time_ctf")
}
