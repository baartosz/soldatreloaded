package server

import "core:os"
import "core:testing"
import "core:time"

import net "../../core/network"
import res "../../core/resources"
import "../../core/utils"

// A standalone Mach gather server: this tree's client signs in with its extended Mach
// Hello, receives the gather state and map pool through extension packets, and joins
// the public queue with a Mach extension action.
GATHER_MACH_TEST_PORT :: 40050
GATHER_MACH_ACCEPT_PORT :: 40058

@(test)
gather_mach_queue :: proc(t: ^testing.T) {
	gather_test_enter_assets()
	testing.expect(t, net.net_init())
	defer net.net_shutdown()

	dir, db_path, db, db_ok := gtest_temp_db(t, "soldatreloaded_gather_mach_test")
	if !db_ok do return
	defer os.remove_all(dir)
	defer gather_db_close(&db)
	now := i64(time.to_unix_seconds(time.now()))
	account := gtest_seed_account(&db, "MachPlayer", "machtoken", 1000, now)
	testing.expect(t, account != 0, "seeded the account")
	old_account := gtest_seed_account(&db, "OldMach", "oldmachtoken", 1000, now)
	testing.expect(t, old_account != 0, "seeded the old-client account")

	config: res.Server_Config
	sv := gtest_start_gather(t, &config, GATHER_MACH_TEST_PORT, db_path, .Mach)
	defer server_destroy(sv)
	testing.expect(t, sv.options.protocol == .Mach)
	testing.expect(t, sv.game.settings.rope && sv.game.settings.downroll, "the Mach gather allows rope and glide roll")
	testing.expect(t, .Shuriken not_in sv.game.settings.guns_off && .Lightsaber in sv.game.settings.guns_off, "and shuriken, but not the lightsaber")

	c := new(GTest_Client)
	defer free(c)
	testing.expect(t, gtest_open(c, "MachPlayer", "machtoken", GATHER_MACH_TEST_PORT, .Mach))
	clients := [1]^GTest_Client{c}
	joined := false
	for _ in 0 ..< 120 {
		gtest_pump(sv, clients[:], 1)
		if c.welcomed && c.has_state && c.has_pool {
			joined = true
			break
		}
	}
	testing.expect(t, joined, "the Mach client joined, and got the gather state and map pool as extensions")
	testing.expect(t, c.state.phase == .Idle && !c.state.queued, "idle and not queued")
	testing.expect(t, c.pool.count == net.GATHER_POOL_MAX, "the fifteen-map pool came")

	gtest_action(c, .Join_Queue, 0)
	queued := false
	for _ in 0 ..< 80 {
		gtest_pump(sv, clients[:], 1)
		if c.state.queued && c.state.queue_count == 1 {
			queued = true
			break
		}
	}
	testing.expect(t, queued, "the Mach Gather_Action joined the public queue")
	testing.expect(t, c.state.queue_eligible, "and the state says so")

	gtest_action(c, .Leave_Queue, 0)
	left := false
	for _ in 0 ..< 80 {
		gtest_pump(sv, clients[:], 1)
		if !c.state.queued && c.state.queue_count == 0 {
			left = true
			break
		}
	}
	testing.expect(t, left, "and leaving emptied it")

	// A Mach client from before the current stream formats has the token, but not the
	// rope/glide-roll/shuriken streams the gather now uses; it is told to update.
	legacy := new(GTest_Client)
	defer free(legacy)
	testing.expect(t, gtest_open(legacy, "OldMach", "oldmachtoken", GATHER_MACH_TEST_PORT, .Mach))
	legacy.legacy_mach = true
	defer if legacy.link.host != nil do net.net_close(&legacy.link)
	legacy_clients := [1]^GTest_Client{legacy}
	denied := false
	for _ in 0 ..< 80 {
		gtest_pump(sv, legacy_clients[:], 1)
		if legacy.denied {
			denied = true
			break
		}
	}
	testing.expect(t, denied, "an old Mach client is refused by a gather")
	testing.expect_value(t, utils.short_string_text(&legacy.denial.reason), "this Mach gather server needs the current client; update the game")
}

// Six Mach clients queue and accept: the extension-packeted accept actions reach the
// server, and the gather starts only once all six accept.
@(test)
gather_mach_accept_window :: proc(t: ^testing.T) {
	gather_test_enter_assets()
	testing.expect(t, net.net_init())
	defer net.net_shutdown()

	dir, db_path, db, db_ok := gtest_temp_db(t, "soldatreloaded_gather_mach_accept_test")
	if !db_ok do return
	defer os.remove_all(dir)
	now := i64(time.to_unix_seconds(time.now()))
	names := [6]string{"M1", "M2", "M3", "M4", "M5", "M6"}
	tokens := [6]string{"ma1", "ma2", "ma3", "ma4", "ma5", "ma6"}
	for i in 0 ..< 6 {
		testing.expectf(t, gtest_seed_account(&db, names[i], tokens[i], i32(1000 + i * 10), now) != 0, "seed %s", names[i])
	}
	gather_db_close(&db)

	config: res.Server_Config
	sv := gtest_start_gather(t, &config, GATHER_MACH_ACCEPT_PORT, db_path, .Mach)
	defer free(sv)
	defer server_destroy(sv)

	clients: [6]^GTest_Client
	for i in 0 ..< 6 {
		c := new(GTest_Client)
		clients[i] = c
		testing.expectf(t, gtest_open(c, names[i], tokens[i], GATHER_MACH_ACCEPT_PORT, .Mach), "connect %s", names[i])
	}
	defer for c in clients do free(c)
	defer for c in clients do if c.link.host != nil do net.net_close(&c.link)
	live := make([dynamic]^GTest_Client)
	defer delete(live)
	for c in clients do append(&live, c)
	testing.expect(t, gtest_clients_ready(sv, live[:], true), "all six Mach clients connected")

	for c in live do gtest_action(c, .Join_Queue, 0)
	for _ in 0 ..< 120 {
		gtest_pump(sv, live[:], 1)
		if sv.gather.phase == .Accept do break
	}
	testing.expect_value(t, sv.gather.phase, net.Gather_Phase.Accept)
	testing.expect(t, !sv.gather.active, "the Mach gather waits for acceptance")
	gtest_pump(sv, live[:], 8)
	for c in live {
		testing.expectf(t, c.state.phase == .Accept && c.state.queued, "%s got the Mach accept state", c.name)
		testing.expectf(t, c.state.my_team == .None && c.state.roster_count == 0, "%s sees no team during accept", c.name)
	}

	gtest_accept_six(t, sv, live[:])
	for _ in 0 ..< 120 {
		gtest_pump(sv, live[:], 1)
		if sv.gather.active && sv.gather.phase == .Vote do break
	}
	testing.expect(t, sv.gather.active && sv.gather.phase == .Vote, "all six Mach clients accepting starts the gather")
}
