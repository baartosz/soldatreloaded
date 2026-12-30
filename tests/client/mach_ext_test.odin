package client_test

import "core:testing"

import "../../apps/client/online"

// A Mach round's world and streams wait for the Map extension that carries its current
// fields; an NMS Map needs no such extension.
@(test)
mach_map_waits_for_current_fields :: proc(t: ^testing.T) {
	line: online.Line
	line.hello_extended = true
	line.mapped = true
	testing.expect(t, !online.line_take_map(&line), "a Mach Map waits for its current fields")
	testing.expect(t, !online.line_has_map(&line), "and the hub waits too")
	line.map_info = true
	testing.expect(t, online.line_has_map(&line), "with them the Map is ready")
	testing.expect(t, online.line_take_map(&line), "and can be taken")

	line.hello_extended = false
	line.mapped = true
	line.map_info = false
	testing.expect(t, online.line_has_map(&line) && online.line_take_map(&line), "an NMS Map never waits for Mach fields")
}
