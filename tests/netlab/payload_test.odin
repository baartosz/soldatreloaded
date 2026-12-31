package netlab_test

import "core:fmt"
import "core:reflect"
import "core:strings"
import "core:testing"

import "../../apps/client/online"
import "../../apps/server"
import "../../core/game"
import net "../../core/network"
import "../../core/nettrace"
import res "../../core/resources"
import "../../core/utils"

// This test is to give you rough idea how much you've affected payloads sizes between player and the server..
// It makes bots play exactly the same game every time and counts the bytes sent.
// Feel free to update the numbers in EXPECTED_PAYLOADS if you changed the netcode and you think its alright.
// If you dont know why this test broke, you're probably doing something wrong.
//
// It is left out unless asked for:
//
//   odin test tests/netlab -define:NETLAB_PAYLOAD=true -define:ODIN_TEST_NAMES=netlab_test.r13_payload

NETLAB_PAYLOAD :: #config(NETLAB_PAYLOAD, false)

Payload :: struct {
	player: f64, // sent by a player, on average
	server: f64, // sent by the server, to all six together
}

EXPECTED_PAYLOADS :: Payload{
	player = 75.112, // bytes sent per player, per tick, on average
	server = 3136.938 // bytes sent by the server to all players per tick
 }

@(private = "file")
LAST_TICK :: 2000 // just the start of a round, to keep it fast

@(private = "file")
PAYLOAD_LINES := [6]nettrace.Fake_Line {
	{delay = 1}, {delay = 4, jitter = 1}, {delay = 6}, // Alpha
	{delay = 2, jitter = 1}, {delay = 4, jitter = 2, loss = 2}, {delay = 5, jitter = 1, duplicate = 1}, // Bravo
}
@(private = "file")
PRIMARIES := [6]res.Weapon{.Desert_Eagles, .MP5, .AK74, .Steyr_AUG, .Spas12, .Ruger77}
@(private = "file")
SECONDARIES := [?]res.Weapon{.USSOCOM, .Knife, .Chainsaw, .LAW, .Shuriken}

@(test)
r13_payload :: proc(t: ^testing.T) {
	if !NETLAB_PAYLOAD do return
	lab := lab_open(t, {delay = 1}, map_name = "ctf_Mint")
	defer lab_close(lab)
	base := game.flag_base(&lab.sv.game.polymap, .Alpha_Flag) // on level ground, where they all fight
	for i in 0 ..< 6 {
		c := lab_join(lab, fmt.tprintf("Player %d", i + 1))
		if !lab_expect(lab, lab_enter(lab, c, 1 if i < 3 else 2), "client %d in", i) do return
		lab.sv.game.world.spawns_set[c.line.slot] = base + {f32(i) * 25 - 130 if i < 3 else f32(i) * 25 + 40, -5}
		lab.net.conns[i].lines = {.Up = PAYLOAD_LINES[i], .Down = PAYLOAD_LINES[i]}
	}
	lab_run(lab, 120)

	first := len(lab.net.packets)
	ruled := len(lab.rulings)
	word := lab.sv.words.next
	fired: [res.Weapon]int
	keys := game.Rng{SEED}
	moves: [6]game.Buttons
	ticks := 0
	for ; lab.net.now < LAST_TICK; ticks += 1 {
		payload_stage(lab, ticks)
		for c, i in lab.clients do payload_play(c, &moves[i], &keys, base, ticks - i * 5)
		lab_tick(lab)
		for ; word < lab.sv.words.next; word += 1 {
			if shot, is := lab.sv.words.items[word % net.WIRE_QUEUE].word.(game.Shot); is do fired[shot.weapon] += 1
		}
	}

	seen: map[string]int // the server's rulings
	defer delete(seen)
	for ruling in lab.rulings[ruled:] do seen[fmt.tprint(reflect.union_variant_typeid(ruling))] += 1
	bytes, count: [nettrace.Fake_Way][net.Msg_Kind]int
	most: [nettrace.Fake_Way]int
	total: [nettrace.Fake_Way]int
	for p in lab.net.packets[first:] {
		if p.what != .Message || p.copy_of != 0 do continue // a copy is the line's doing
		bytes[p.way][p.kind] += len(p.data) * int(p.tries)
		count[p.way][p.kind] += int(p.tries)
		total[p.way] += len(p.data) * int(p.tries)
		most[p.way] = max(most[p.way], len(p.data))
	}

	now := Payload{player = f64(total[.Up]) / f64(len(lab.clients) * ticks), server = f64(total[.Down]) / f64(ticks)}
	said := strings.builder_make(context.temp_allocator)
	fmt.sbprintfln(&said, "payload: a player sends %.3f bytes a tick on average, the server %.3f to all %d, over %d ticks", now.player, now.server, len(lab.clients), ticks)
	for way in nettrace.Fake_Way do for kind in net.Msg_Kind do if n := count[way][kind]; n > 0 {
		fmt.sbprintfln(&said, "  %-4v %-12v %6d sent, %8d bytes, %6.1f each", way, kind, n, bytes[way][kind], f64(bytes[way][kind]) / f64(n))
	}
	fmt.sbprintfln(&said, "  the largest: %d up, %d down; %v, %v", most[.Up], most[.Down], seen, fired)
	fmt.print(strings.to_string(said))

	if ODIN_OS != .Linux || ODIN_ARCH != .amd64 do return
	// the scene had in it what it is there to weigh
	for what in ([?]typeid{game.Damage, game.Kill, game.Respawn, game.Gun_Drop, game.Flag_Grab, game.Flag_Capture, game.Pickup}) {
		lab_expect(lab, seen[fmt.tprint(what)] > 0, "a %v in it", what)
	}
	for gun in SECONDARIES do lab_expect(lab, fired[gun] > 0, "the %v is used", gun)
	for gun in PRIMARIES[1:] do lab_expect(lab, fired[gun] > 0, "the %v is used", gun) // all but the Eagles, put away before a shot
	lab_expect(lab, fired[.Frag_Grenade] > 0, "a grenade is thrown")
	for kind in ([?]net.Msg_Kind{.Client_State, .Chat}) do lab_expect(lab, count[.Up][kind] > 0, "a %v up", kind)
	for kind in ([?]net.Msg_Kind{.Snapshot, .Chat, .Text}) do lab_expect(lab, count[.Down][kind] > 0, "a %v down", kind)

	if payload_same(now.player, EXPECTED_PAYLOADS.player) && payload_same(now.server, EXPECTED_PAYLOADS.server) do return
	testing.expectf(t, false, `the bytes sent in play have changed:

  a player, on average      %s
  the server, to all six    %s

  This test is here to give you rough idea how much you've affected payloads sizes between player and the server..
  It makes bots play exactly the same game every time and counts the bytes sent.
  Feel free to update the numbers in EXPECTED_PAYLOADS if you changed the netcode and you think its alright.
  If you dont know why this test broke, you're probably doing something wrong.

  EXPECTED_PAYLOADS :: Payload{{player = %.3f, server = %.3f}}
`, payload_change(now.player, EXPECTED_PAYLOADS.player), payload_change(now.server, EXPECTED_PAYLOADS.server), now.player, now.server)
}

// The same, as EXPECTED_PAYLOADS has it written.
@(private = "file")
payload_same :: proc(now, was: f64) -> bool {return abs(now - was) < 0.00051}

@(private = "file")
payload_change :: proc(now, was: f64) -> string {
	if payload_same(now, was) do return "as it was"
	return fmt.tprintf("%.3f -> %.3f bytes a tick (%+.3f, %+.2f%%)", was, now, now - was, (now - was) / max(was, 1) * 100)
}

// What is done to the players, by the ticks played: their guns, a flag and the kits come
// to them, and what they say.
@(private = "file")
payload_stage :: proc(lab: ^Lab, at: int) {
	red, blue := lab.clients[0], lab.clients[3]
	switch at {
	case 0:
		for c, i in lab.clients {
			c.loadout = {PRIMARIES[i], SECONDARIES[i % len(SECONDARIES)], .Rope if i == 3 else .Jets}
			for s in sides_of(lab, c) {
				s.loadout = c.loadout
				s.arsenal.primary = game.weapon_state(&lab.sv.game.resources, c.loadout.primary)
				s.arsenal.secondary = game.weapon_state(&lab.sv.game.resources, c.loadout.secondary)
				s.arsenal.primary.fire_count = 0
			}
		}
	case 20:
		flag_put(lab, .Bravo_Flag, server_of(lab, red).body.pos)
	case 60:
		online.line_say(&red.line, "here they all come!", false, false)
		online.line_say(&red.line, "/victory", false, false)
	case 100:
		m := net.Msg_Text{place = .Screen, seconds = 2, scale = 1, color = {255, 255, 255, 255}}
		utils.short_string_set(&m.text, "a script's word")
		server.text_send(lab.sv, &m)
	case 140:
		online.line_say(&red.line, "cover me", true, false)
	case 220:
		game.thing_create(&lab.sv.game.world, &lab.sv.game.resources, .Medical_Kit, server_of(lab, blue).body.pos)
		game.thing_create(&lab.sv.game.world, &lab.sv.game.resources, .Grenade_Kit, server_of(lab, red).body.pos)
	}
}

// A player's keys: at the nearest enemy, about the base, a flag brought home, and by the
// ticks played a grenade, a reload, the other gun, a gun dropped.
@(private = "file")
payload_play :: proc(c: ^Lab_Client, move: ^game.Buttons, keys: ^game.Rng, base: utils.Vec2, at: int) {
	choices := [?]game.Buttons{{.Left}, {.Right}, {.Left, .Jump}, {.Right, .Jump}, {.Left, .Jet}, {.Right, .Jet}, {.Crouch}, {.Right, .Prone}, {}}
	if (at + 60) % 15 == 0 do move^ = choices[game.rng_below(keys, len(choices))]
	me := client_me(c)
	c.buttons = move^
	if off := me.body.pos.x - base.x; abs(off) > 250 || me.carrying.held != nil && me.team == .Alpha {
		c.buttons = c.buttons - {.Left, .Right, .Crouch, .Prone} + {.Left if off > 0 else .Right}
	}

	if me.arsenal.primary.weapon == .LAW do c.buttons = {.Crouch} // it fires from there alone

	near := f32(1e9)
	for &other in c.world.world.soldiers {
		if !other.active || other.vitals.dead || other.team == me.team do continue
		if d := utils.length(other.body.pos - me.body.pos); d < near do near, c.aim = d, other.body.pos + {0, -8}
	}
	switch at {
	case 40 ..< 70:   c.buttons += {.Throw}
	case 150 ..< 153: c.buttons += {.Reload}
	case 210 ..< 213, 310 ..< 313: c.buttons += {.Change}
	case 250 ..< 280: c.buttons += {.Drop} if me.arsenal.primary.weapon == .Shuriken else {.Fire} // which is thrown by that key
	case 330 ..< 333: c.buttons += {.Drop}
	case 120 ..< 123: // the trigger let go of
	case:             if near < 600 && at %% 50 < 44 do c.buttons += {.Fire} // let go of now and then, for the guns that ask it
	}
}
