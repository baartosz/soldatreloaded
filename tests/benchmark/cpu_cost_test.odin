#+build amd64
package benchmark_test

import "core:sys/valgrind"
import "core:testing"

import "../../apps/server"
import "../../core/nettrace"
import netlab "../netlab"

// What a tick of capture the flag costs the server and a client, in instructions, counted by
// callgrind. Left out unless asked for: scripts/netlab-callgrind.py builds it, runs it under
// valgrind and says what came of it, beside an earlier run's if one was kept.
//
// Three on three, each a real client on a line of its own and played by one of the game's bots.
// Only the server's tick (cpu_cost_server) and the clients' (cpu_cost_clients) are counted: not the
// joins, the bots' thinking, nor the lab's own records, which aren't kept. The network made up
// is in it where they send and receive, under a hundredth of it, in ENet's place, whose cost
// isn't seen. A client's is its netcode and its world, without drawing or sound.
//
// The run is the same every time, so two builds that play the same differ only by what their
// code costs. A change to how the game or its netcode plays makes it another match, with other
// work in it: `game` below, a sum of where everyone was all along, says which it is.

// Feel free to update the numbers in EXPECTED_CPU_COST if you know why they changed and think it's
// alright: the script fails when they are off by a single instruction, and says what to put.
// The test can't hold to them itself, as only callgrind knows the counts.

Cpu_Cost :: struct {
	server: int, // instructions a tick, for all six
	client: int, // instructions a tick, the mean of the six
	game:   u64, // the match they were counted in
}

// read by the script, from here
EXPECTED_CPU_COST :: Cpu_Cost{
	server = 1_668_644,
	client = 453_501,
	game   = 0xaaea2deed0d7f206,
}

NETLAB_CPU_COST :: #config(NETLAB_CPU_COST, false)

@(test)
cpu_cost_ctf :: proc(t: ^testing.T) {
	if !NETLAB_CPU_COST do return
	lab := ctf_open(t, valgrind.toggle_collect)
	defer netlab.lab_close(lab)
	if t.error_count > 0 do return
	played := ctf_played(lab)
	valgrind.start_instrumentation()
	for _ in 0 ..< CTF_TICKS {
		nettrace.fake_net_step(&lab.net)
		valgrind.toggle_collect()
		cpu_cost_server(lab)
		cpu_cost_clients(lab)
		valgrind.toggle_collect()

		ctf_see(&played, lab)
		free_all(context.temp_allocator)
	}
	valgrind.stop_instrumentation()

	ctf_say(&played, lab, "cpu_cost_ctf") // read by the script
}

// Procedures of their own, never inlined: the script finds each side's part by its name.
@(private = "file")
cpu_cost_server :: #force_no_inline proc(lab: ^netlab.Lab) {
	server.server_pump(lab.sv, server.TICK_SECONDS)
}

@(private = "file")
cpu_cost_clients :: #force_no_inline proc(lab: ^netlab.Lab) {
	for c in lab.clients do netlab.client_tick(c)
}
