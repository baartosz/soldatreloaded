package netlab_test

import sa "core:container/small_array"

import "../../core/game"
import res "../../core/resources"

// Do my hits count, and do I see the ones that do? Used by the quality benchmark, over whole matches,
// and by the strips, over one scene. Kept apart from the game's own counter (core/network/eats.odin):
// that one calls a hit unseen if it kills in the same frame, because the target is already dead when
// the bullet lands.

// ticks. A hit that lands later than this after a wound is another bullet's: the Steyr fires every 5 or so
EARLY_MOST :: 4
@(private = "file")
NEVER :: 2 * game.TICK_RATE // a hit with no word of it for this long gets none

Hit_Count :: struct {
	hits:   int, // my hits, on my screen
	told:   int, // my hits that the server counted, as I was told of them
	unseen: int, // of those, the ones that never landed on my screen (the scene bug_07)
	early:  int, // and the ones I was told of before they landed on my screen (the scene bug_06)
}

Hits :: struct {
	counts: [6]Hit_Count, // by the shooter, as in lab.clients
	// The hits I saw that no wound came of yet, and the wounds I was told of that I saw no hit for yet.
	// When they came, in ticks, by [shooter][target], the oldest first: the messages don't say which
	// bullet a wound is from.
	landed, wounds: [6][6][dynamic]int,
}

hits_destroy :: proc(h: ^Hits) {
	for k in 0 ..< 6 do for j in 0 ..< 6 {
		delete(h.landed[k][j])
		delete(h.wounds[k][j])
	}
	h^ = {}
}

// After every tick, `now` counting them. With a `gun`, only what that one hits.
hits_tick :: proc(h: ^Hits, lab: ^Lab, now: int, gun: Maybe(res.Weapon) = nil) {
	for c, k in lab.clients do if c.made {
		count := &h.counts[k]
		me := client_me(c)
		on_corpse: [6]bool // who was dead already as my bullet landed in this tick
		for event in sa.slice(&c.world.output.events) {
			hit := event.(game.Hit) or_continue
			if only, is := gun.?; is && hit.weapon != only do continue
			target := &c.world.world.soldiers[hit.target]
			if hit.shooter != c.line.slot || hit.target == c.line.slot || hit.amount <= 0 || !target.active || target.team == me.team do continue
			j := client_of(lab, hit.target) or_continue
			if told_first := &h.wounds[k][j]; len(told_first) > 0 {
				ordered_remove(told_first, 0)
				count.early += 1
				count.hits += 1
			} else if target.vitals.dead do on_corpse[j] = true
			else {
				append(&h.landed[k][j], now)
				count.hits += 1
			}
		}
		for ruling in sa.slice(&c.world.output.rulings) {
			wound := ruling.(game.Damage) or_continue
			if wound.attacker != c.line.slot || wound.target == c.line.slot || wound.health_before <= 0 do continue
			if only, is := gun.?; is && wound.weapon != only do continue
			j := client_of(lab, wound.target) or_continue
			count.told += 1
			if on_corpse[j] { // it landed in the very frame I was told
				count.hits += 1
				continue
			}
			seen := &h.landed[k][j]
			for len(seen) > 0 && now - seen[0] > NEVER do ordered_remove(seen, 0)
			if len(seen) > 0 do ordered_remove(seen, 0)
			else do append(&h.wounds[k][j], now)
		}
		for &waiting in h.wounds[k] do for len(waiting) > 0 && now - waiting[0] >= EARLY_MOST {
			ordered_remove(&waiting, 0)
			count.unseen += 1
		}
	}
}

// Which of the clients plays this soldier.
client_of :: proc(lab: ^Lab, slot: game.Soldier_Id) -> (k: int, ok: bool) {
	for c, i in lab.clients do if c.made && c.line.slot == slot do return i, true
	return
}
