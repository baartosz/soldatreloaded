package benchmark_test

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import sa "core:container/small_array"

import "../../apps/server"
import "../../core/game"
import "../../core/nettrace"
import res "../../core/resources"
import "../../core/utils"
import netlab "../netlab"

// What the netcode makes of a line, for those who play on it: whether their hits count, whether
// the others are where they are shown, how late all of it is, how long it takes to mend.
//
// !! Run it with scripts/netlab-quality.py: it plays every line on many seeds, and says what
// changed since a run before.
//
// Three on three on ctf_Ash, played by the game's bots from what each one's client shows, all six
// on the same line, all with the same gun and no grenades: so that what a line does to one kind of
// shot isn't mixed with what another does to another. One match a run, its line, gun and seed by
// QUALITY_LINE, QUALITY_GUN and QUALITY_SEED in the environment.

NETLAB_QUALITY :: #config(NETLAB_QUALITY, false)
QUALITY_SECONDS :: #config(QUALITY_SECONDS, 60)

@(private = "file")
Quality_Line :: struct {
	name: string,
	line: nettrace.Fake_Line,
	out:  int, // ticks that a player's line is out, one player after another; 0 for never
}
@(private = "file", rodata)
QUALITY_LINES := [?]Quality_Line {
	{"clean",  {delay = 1}, 0},             // a ping of 33
	{"far",    {delay = 4}, 0},             // 150
	{"jitter", {delay = 4, jitter = 3}, 0}, // 150, a packet up to 50 ms later than it should be
	{"loss",   {delay = 4, loss = 5}, 0},   // 150, one in twenty lost
	{"outage", {delay = 4}, 30},            // 150, and half a second of nothing now and then
}
@(private = "file")
OUTAGE_EVERY :: 6 * game.TICK_RATE // from one player's to the next one's
@(private = "file")
MENDED_FOR :: 10 // ticks that all must be right, to be called mended
@(private = "file")
NEVER_MENDED :: OUTAGE_EVERY - 60 // and what it counts as if it isn't by then

@(private = "file")
OUT_OF_PLACE :: f32(10) // units: about a soldier's half width
@(private = "file")
THROWN :: f32(30) // units in a tick: faster than anyone goes

@(private = "file", rodata)
QUALITY_GUNS := [?]struct {name: string, gun: res.Weapon} {
	{"steyr", .Steyr_AUG},  // a stream of bullets
	{"m79", .M79},          // blasts
	{"barrett", .Barrett},  // one shot, that must be right
	{"spas12", .Spas12},    // pellets, many at once
}

// Each the sum of what was seen over how often it was looked for; the script has what they mean.
@(private = "file")
Measure :: enum {Uncounted, Unseen, Place, Far_Out, Apart, View, Moved, Thrown, Told, Covered, Mended}

@(private = "file")
Sum :: struct {
	of, over: f64,
}

@(private = "file")
add :: proc(sum: ^Sum, of: f64, over: f64 = 1) {
	sum.of += of
	sum.over += over
}

// The server's soldiers after one of its ticks.
@(private = "file")
Placed :: struct {
	tick:     u32,
	soldiers: [6]struct {alive: bool, life: u8, pos: utils.Vec2},
}

@(private = "file")
placed_of :: proc(g: ^game.Game, lab: ^netlab.Lab) -> (p: Placed) {
	p.tick = g.world.tick
	for c, k in lab.clients {
		s := &g.world.soldiers[c.line.slot]
		p.soldiers[k] = {s.active && !s.vitals.dead, s.vitals.life, s.body.pos}
	}
	return
}

// A client's line gone, and how its screen comes back.
@(private = "file")
Outage :: struct {
	who:    int,
	until:  int, // the tick it is back, 0 for none to watch
	behind: int, // how far behind its view was before
	right:  int, // ticks that all has been right in a row
}

@(test)
quality_ctf :: proc(t: ^testing.T) {
	if !NETLAB_QUALITY do return
	context.allocator = runtime.heap_allocator()
	name := os.get_env("QUALITY_LINE", context.allocator)
	seed, seeded := strconv.parse_u64(os.get_env("QUALITY_SEED", context.allocator))
	on: ^Quality_Line
	for &l in QUALITY_LINES do if l.name == name do on = &l
	gun := res.Weapon.Punch
	armed := os.get_env("QUALITY_GUN", context.allocator)
	for g in QUALITY_GUNS do if g.name == armed do gun = g.gun
	if !testing.expect(t, on != nil && seeded && gun != .Punch, "run it with scripts/netlab-quality.py") do return

	lab := netlab.lab_open(t, {delay = 1}, seed * 101)
	defer netlab.lab_close(lab)
	rng := game.Rng{seed * 7919}
	loadouts: [6]game.Loadout
	for &loadout in loadouts do loadout = {gun, .USSOCOM, .Jets} // the bots fight with the first
	if !netlab.lab_six(lab, loadouts[:]) do return
	lines: [6]nettrace.Fake_Line
	for &line in lines do line = on.line
	netlab.lab_lines(lab, lines[:])
	netlab.lab_play_all(lab, &rng)
	for c in lab.clients do c.aside, c.line.tap = proc "c" () {}, nil // no demo of it
	tick :: proc(lab: ^netlab.Lab) { // without the lab's own record of it
		for c in lab.clients do for s in netlab.sides_of(lab, c) do s.arsenal.grenades = 0
		nettrace.fake_net_step(&lab.net)
		server.server_pump(lab.sv, server.TICK_SECONDS)
		for c in lab.clients do netlab.client_tick(c)
	}
	for _ in 0 ..< 5 * game.TICK_RATE { // the views settled on the line
		tick(lab)
		free_all(context.temp_allocator)
	}
	corrected, unseen, awarded: f64
	for c in lab.clients {
		c.line.stream.eats = {}
		corrected -= f64(c.line.stream.stats.correction)
	}

	sums: [Measure]Sum
	past := make([]Placed, 256)
	defer delete(past)
	last: [6]Placed
	// bullets of the one in the other: those the other isn't told of yet, and those it was told
	// of before the one's own screen came to them
	fired, told: [6][6][dynamic]Bullet
	defer for k in 0 ..< 6 do for j in 0 ..< 6 {
		delete(fired[k][j])
		delete(told[k][j])
	}
	outage: Outage
	strays: [6][dynamic]Stray // hits by anything but the gun: fists, mostly
	defer for list in strays do delete(list)

	for now in 0 ..< QUALITY_SECONDS * game.TICK_RATE {
		if on.out > 0 && now % OUTAGE_EVERY == 0 {
			who := now / OUTAGE_EVERY % 6
			outage = {who = who, until = now + on.out, behind = behind_of(lab, lab.clients[who])}
			lab.net.conns[lab.clients[who].id].lines = {.Up = {loss = 100}, .Down = {loss = 100}}
		}
		if outage.until == now && now > 0 {
			lab.net.conns[lab.clients[outage.who].id].lines = {.Up = on.line, .Down = on.line}
		}
		tick(lab)
		past[lab.sv.game.world.tick % 256] = placed_of(lab.sv.game, lab)
		screens: [6]Placed
		for c, k in lab.clients do screens[k] = placed_of(c.world, lab)

		for c, k in lab.clients {
			me := netlab.client_me(c)
			its := &screens[k]
			then := &past[its.tick % 256]
			known := then.tick == its.tick
			add(&sums[.View], f64(behind_of(lab, c)))
			right := known
			for j in 0 ..< 6 {
				mine := &its.soldiers[j]
				if j == k {
					was := &last[k].soldiers[k]
					if !mine.alive || !was.alive || mine.life != was.life do continue
					add(&sums[.Thrown], 1 if utils.length(mine.pos - was.pos) > THROWN else 0)
					continue
				}
				theirs, really := &then.soldiers[j], &screens[j].soldiers[j]
				if mine.alive do sums[.Moved].over += 1
				if known && mine.alive && theirs.alive && mine.life == theirs.life {
					off := utils.length(mine.pos - theirs.pos)
					add(&sums[.Place], f64(off))
					add(&sums[.Far_Out], 1 if off > OUT_OF_PLACE else 0)
					right &&= off <= OUT_OF_PLACE
				} else if known do right &&= mine.alive == theirs.alive
				if mine.alive && really.alive && mine.life == really.life {
					add(&sums[.Apart], f64(utils.length(mine.pos - really.pos)))
				}
			}
			last[k] = its^

			for event in sa.slice(&c.world.output.events) {
				hit := event.(game.Hit) or_continue
				target := &c.world.world.soldiers[hit.target]
				if hit.shooter != c.line.slot || hit.target == c.line.slot || hit.amount <= 0 || !target.active || target.team == me.team do continue
				j := whose(lab, hit.target)
				shot := Bullet{now, now - int(hit.airtime), in_sight(c.world, c.line.slot, hit.target)}
				if target.vitals.dead { // no wound to come, but it may be the one that it is told to have died of
					if hit.weapon == gun && hit.part != 0 do if wound, early := oldest(&told[k][j], now); early do bullet_told(&sums, shot, wound)
					continue
				}
				if hit.weapon != gun {
					append(&strays[k], Stray{its.tick - 1, hit.target})
					continue
				}
				sums[.Uncounted].over += 1
				if hit.part == 0 || gun == .M79 do continue // a blast: it doesn't say how long it flew
				if wound, early := oldest(&told[k][j], now); early do bullet_told(&sums, shot, wound)
				else do append(&fired[k][j], shot)
			}
			for eat in sa.slice(&c.line.stream.eats.recent) {
				// neither one of its own team's, which rightly wounds nobody, nor one on someone killed meanwhile
				if eat.cause == .Target_Gone || me.team == c.world.world.soldiers[eat.target].team do continue
				stray := false
				for s in strays[k] do stray ||= s == {eat.tick, eat.target}
				if !stray do sums[.Uncounted].of += 1
			}
			sa.clear(&c.line.stream.eats.recent)

			if outage.who == k && outage.until > 0 && now >= outage.until {
				right &&= abs(behind_of(lab, c) - outage.behind) <= 2
				outage.right = outage.right + 1 if right else 0
				if took := now - outage.until; outage.right == MENDED_FOR || took >= NEVER_MENDED {
					add(&sums[.Mended], f64(took - MENDED_FOR + 1 if outage.right == MENDED_FOR else NEVER_MENDED))
					outage.until = 0
				}
			}
		}

		// a wound as its target hears of it: after every client's hits of this tick
		for c, k in lab.clients do for ruling in sa.slice(&c.world.output.rulings) {
			wound := ruling.(game.Damage) or_continue
			if wound.target != c.line.slot || wound.attacker == c.line.slot || wound.health_before <= 0 || wound.weapon != gun do continue
			if wound.part == 0 || gun == .M79 do continue // a blast, which goes round corners too
			shooter := whose(lab, wound.attacker)
			wounded := Bullet{now, now, in_sight(c.world, wound.attacker, c.line.slot)}
			if shot, seen := oldest(&fired[shooter][k], now); seen do bullet_told(&sums, shot, wounded)
			else do append(&told[shooter][k], wounded)
		}
		free_all(context.temp_allocator)
	}

	for c in lab.clients {
		corrected += f64(c.line.stream.stats.correction)
		unseen += f64(c.line.stream.eats.stats.unseen)
		awarded += f64(c.line.stream.eats.stats.awarded)
	}
	sums[.Moved].of = corrected
	sums[.Unseen] = {unseen, unseen + awarded}

	// read by the script: what was seen over how often it was looked for
	said := strings.builder_make()
	defer strings.builder_destroy(&said)
	fmt.sbprintf(&said, "quality: line=%s gun=%s seed=%d", name, armed, seed)
	for sum, what in sums do fmt.sbprintf(&said, " %v=%.6f/%.0f", what, sum.of, sum.over)
	fmt.println(strings.to_string(said))
}

// How many ticks behind the server's present the client's screen is.
@(private = "file")
behind_of :: proc(lab: ^netlab.Lab, c: ^netlab.Lab_Client) -> int {
	return int(lab.sv.game.world.tick) - int(c.world.world.tick)
}

@(private = "file")
Stray :: struct {
	tick:   u32, // on show as it struck, as an Eat has it
	target: game.Soldier_Id,
}

// A bullet that struck, as the shooter's screen has it or as the target heard of it.
@(private = "file")
Bullet :: struct {
	now:     int,
	trigger: int,  // when it was fired; the shooter's alone to say
	sight:   bool, // the two in sight of each other, on that screen
}

@(private = "file")
bullet_told :: proc(sums: ^[Measure]Sum, shot, wound: Bullet) {
	add(&sums[.Told], f64(wound.now - shot.trigger))
	add(&sums[.Covered], 1 if shot.sight && !wound.sight else 0)
}

// Takes the oldest out of `list`, those left from over two seconds ago thrown away: the other
// side of them never came.
@(private = "file")
oldest :: proc(list: ^[dynamic]Bullet, now: int) -> (it: Bullet, ok: bool) {
	for len(list) > 0 && now - list[0].now > 2 * game.TICK_RATE do ordered_remove(list, 0)
	if len(list) == 0 do return
	it = list[0]
	ordered_remove(list, 0)
	return it, true
}

// Whether nothing that stops a bullet stands between the two, from middle to middle.
@(private = "file")
in_sight :: proc(g: ^game.Game, from, to: game.Soldier_Id) -> bool {
	a, b := &g.world.soldiers[from], &g.world.soldiers[to]
	_, blocked := res.ray_cast(&g.polymap, a.body.pos + {0, -8}, b.body.pos + {0, -8}, 5000, res.Ray_Filter{bullet = true, team = a.team})
	return !blocked
}

@(private = "file")
whose :: proc(lab: ^netlab.Lab, slot: game.Soldier_Id) -> int {
	for c, k in lab.clients do if c.line.slot == slot do return k
	panic("a soldier of none of the six")
}
