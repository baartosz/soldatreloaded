#+build amd64
package benchmark_test

import "core:fmt"
import "core:hash"
import "core:sys/valgrind"
import "core:testing"

import sa "core:container/small_array"

import "../../apps/server"
import "../../core/game"
import "../../core/nettrace"
import netlab "../netlab"

// What a tick of capture the flag costs the server and a client, in instructions, counted by
// callgrind. Left out unless asked for: scripts/netlab-callgrind.py builds it, runs it under
// valgrind and says what came of it, beside an earlier run's if one was kept.
//
// Three on three, each a real client on a line of its own and played by one of the game's bots.
// Only the server's tick (cost_server) and the clients' (cost_clients) are counted: not the
// joins, the bots' thinking, nor the lab's own records, which aren't kept. The network made up
// is in it where they send and receive, under a hundredth of it, in ENet's place, whose cost
// isn't seen. A client's is its netcode and its world, without drawing or sound.
//
// The run is the same every time, so two builds that play the same differ only by what their
// code costs. A change to how the game or its netcode plays makes it another match, with other
// work in it: `game` below, a sum of where everyone was all along, says which it is.

// Feel free to update the numbers in EXPECTED_COST if you know why they changed and think it's
// alright: the script fails when they are off by a single instruction, and says what to put.
// The test can't hold to them itself, as only callgrind knows the counts.

Cost :: struct {
	server: int, // instructions a tick, for all six
	client: int, // instructions a tick, the mean of the six
	game:   u64, // the match they were counted in
}

// read by the script, from here
EXPECTED_COST :: Cost{
	server = 1_668_492,
	client = 453_458,
	game   = 0xaaea2deed0d7f206,
}

NETLAB_COST :: #config(NETLAB_COST, false)
COST_SECONDS :: #config(COST_SECONDS, 15)
COST_SEED :: #config(COST_SEED, 7) // a match with deaths and a flag taken

@(private = "file")
COST_LINES := [6]nettrace.Fake_Line {
	{delay = 1}, {delay = 2, jitter = 1}, {delay = 4, jitter = 1}, // Alpha: a ping of 33, 85, 150
	{delay = 1}, {delay = 2, jitter = 1}, {delay = 3, jitter = 1, loss = 1}, // Bravo: 33, 85, 120 and losing
}
@(private = "file")
COST_LOADOUTS := [6]game.Loadout {
	{.AK74, .USSOCOM, .Jets}, {.M79, .USSOCOM, .Jets}, {.Barrett, .USSOCOM, .Jets},
	{.Desert_Eagles, .USSOCOM, .Jets}, {.MP5, .USSOCOM, .Jets}, {.Spas12, .USSOCOM, .Jets},
}

@(test)
cost_ctf :: proc(t: ^testing.T) {
	if !NETLAB_COST do return
	lab := netlab.lab_open(t, {delay = 1}, COST_SEED)
	defer netlab.lab_close(lab)
	rng := game.Rng{COST_SEED}
	if !netlab.lab_six(lab, COST_LOADOUTS[:]) do return
	netlab.lab_lines(lab, COST_LINES[:])
	netlab.lab_play_all(lab, &rng)
	netlab.lab_run(lab, 3 * game.TICK_RATE) // the lines settled, everyone off their spawn
	for c in lab.clients do c.aside, c.line.tap = valgrind.toggle_collect, nil

	shots, wounds, deaths, grabs, captures, sent: int
	sum := u64(0xcbf29ce484222325)
	packets := len(lab.net.packets)
	valgrind.start_instrumentation()
	for _ in 0 ..< COST_SECONDS * game.TICK_RATE {
		nettrace.fake_net_step(&lab.net)
		valgrind.toggle_collect()
		cost_server(lab)
		cost_clients(lab)
		valgrind.toggle_collect()

		g := lab.sv.game
		for ruling in sa.slice(&g.output.rulings) do #partial switch _ in ruling {
		case game.Damage:       wounds += 1
		case game.Kill:         deaths += 1
		case game.Flag_Grab:    grabs += 1
		case game.Flag_Capture: captures += 1
		}
		for c in lab.clients {
			for event in sa.slice(&c.world.output.events) do if fired, is := event.(game.Shot_Fired); is && fired.shot.owner == c.line.slot do shots += 1
			for s in netlab.sides_of(lab, c) {
				seen := [3]f32{s.body.pos.x, s.body.pos.y, s.vitals.health}
				sum = hash.fnv64a(([^]u8)(&seen)[:size_of(seen)], sum)
			}
		}
		free_all(context.temp_allocator)
	}
	valgrind.stop_instrumentation()

	for p in lab.net.packets[packets:] do sent += len(p.data)
	// read by the script: names and numbers
	fmt.printfln("cost_ctf: ticks=%d clients=%d shots=%d wounds=%d deaths=%d grabs=%d captures=%d packets=%d bytes=%d game=%016x",
		COST_SECONDS * game.TICK_RATE, len(lab.clients), shots, wounds, deaths, grabs, captures, len(lab.net.packets) - packets, sent, sum)
	testing.expect(t, shots > 0 && deaths > 0, "they fought")
}

// Procedures of their own, never inlined: the script finds each side's part by its name.
@(private = "file")
cost_server :: #force_no_inline proc(lab: ^netlab.Lab) {
	server.server_pump(lab.sv, server.TICK_SECONDS)
}

@(private = "file")
cost_clients :: #force_no_inline proc(lab: ^netlab.Lab) {
	for c in lab.clients do netlab.client_tick(c)
}
