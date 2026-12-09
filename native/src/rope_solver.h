#pragma once
// Compiled version of RopeSim.step() (scripts/rope_sim.gd). Same math, same
// order of operations, same number formats as the GDScript: scalars are
// 64-bit doubles (GDScript's `float`), vectors and stored arrays are 32-bit
// (Godot's Vector3 / PackedFloat32Array). The fingerprint tests check the two
// give bit-identical results.
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/classes/object.hpp>

namespace godot {

class RopeSolverNative : public RefCounted {
	GDCLASS(RopeSolverNative, RefCounted)

protected:
	static void _bind_methods();

public:
	// Advance the RopeSim object `sim` by dt, reading and writing its members.
	void step(Object *sim, double dt);
};

} // namespace godot
