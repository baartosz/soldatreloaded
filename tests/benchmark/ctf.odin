package benchmark_test

import "core:fmt"
import "core:hash"
import "core:testing"

import sa "core:container/small_array"

import "../../core/game"
import "../../core/nettrace"
import netlab "../netlab"

// The match that a tick's cost (cpu_cost_test.odin) and its time (time_test.odin) are taken of: three
// on three on ctf_Ash, each a real client on a line of its own and played by one of the game's
// bots. The same every time.

CTF_SECONDS :: #config(CTF_SECONDS, 15)
CTF_SEED :: #config(CTF_SEED, 7) // a match with deaths and a flag taken
CTF_TICKS :: CTF_SECONDS * game.TICK_RATE

@(private = "file")
CTF_LINES := [6]nettrace.Fake_Line {
	{delay = 1}, {delay = 2, jitter = 1}, {delay = 4, jitter = 1}, // Alpha: a ping of 33, 85, 150
	{delay = 1}, {delay = 2, jitter = 1}, {delay = 3, jitter = 1, loss = 1}, // Bravo: 33, 85, 120 and losing
}
@(private = "file")
CTF_LOADOUTS := [6]game.Loadout {
	{.AK74, .USSOCOM, .Jets}, {.M79, .USSOCOM, .Jets}, {.Barrett, .USSOCOM, .Jets},
	{.Desert_Eagles, .USSOCOM, .Jets}, {.MP5, .USSOCOM, .Jets}, {.Spas12, .USSOCOM, .Jets},
}

// What came of it, for telling one match from another.
Ctf_Played :: struct {
	shots, wounds, deaths, grabs, captures: int,
	packets: int, // sent before it
	sum:     u64, // of where everyone was all along
}

// The match about to begin: everyone in and off their spawn, the lines settled. `aside` is called
// before and after each bot's thinking. The test has failed if it didn't come to that.
ctf_open :: proc(t: ^testing.T, aside: proc "c" ()) -> ^netlab.Lab {
	lab := netlab.lab_open(t, {delay = 1}, CTF_SEED)
	rng := game.Rng{CTF_SEED}
	if !netlab.lab_six(lab, CTF_LOADOUTS[:]) do return lab
	netlab.lab_lines(lab, CTF_LINES[:])
	netlab.lab_play_all(lab, &rng)
	netlab.lab_run(lab, 3 * game.TICK_RATE)
	for c in lab.clients do c.aside, c.line.tap = aside, nil
	return lab
}

ctf_played :: proc(lab: ^netlab.Lab) -> Ctf_Played {
	return {packets = len(lab.net.packets), sum = 0xcbf29ce484222325}
}

// After each tick.
ctf_see :: proc(p: ^Ctf_Played, lab: ^netlab.Lab) {
	for ruling in sa.slice(&lab.sv.game.output.rulings) do #partial switch _ in ruling {
	case game.Damage:       p.wounds += 1
	case game.Kill:         p.deaths += 1
	case game.Flag_Grab:    p.grabs += 1
	case game.Flag_Capture: p.captures += 1
	}
	for c in lab.clients {
		for event in sa.slice(&c.world.output.events) do if fired, is := event.(game.Shot_Fired); is && fired.shot.owner == c.line.slot do p.shots += 1
		for s in netlab.sides_of(lab, c) {
			seen := [3]f32{s.body.pos.x, s.body.pos.y, s.vitals.health}
			p.sum = hash.fnv64a(([^]u8)(&seen)[:size_of(seen)], p.sum)
		}
	}
}

// At the end, in a line of names and numbers.
ctf_say :: proc(p: ^Ctf_Played, lab: ^netlab.Lab, name: string) {
	sent: int
	for packet in lab.net.packets[p.packets:] do sent += len(packet.data)
	fmt.printfln("%s: ticks=%d clients=%d shots=%d wounds=%d deaths=%d grabs=%d captures=%d packets=%d bytes=%d game=%016x",
		name, CTF_TICKS, len(lab.clients), p.shots, p.wounds, p.deaths, p.grabs, p.captures, len(lab.net.packets) - p.packets, sent, p.sum)
	testing.expect(lab.t, p.shots > 0 && p.deaths > 0, "they fought")
}
