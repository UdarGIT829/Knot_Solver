#include "rope_solver.h"

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <unordered_map>
#include <vector>

using namespace godot;

void RopeSolverNative::_bind_methods() {
	ClassDB::bind_method(D_METHOD("step", "sim", "dt"), &RopeSolverNative::step);
}

namespace {

// A GDScript `float` multiplied into a Vector3 is first narrowed to real_t.
inline real_t R(double v) { return (real_t)v; }
inline double D(real_t v) { return (double)v; }

struct State {
	// rope state (owned copies, written back at the end)
	PackedVector3Array pos, prev, vel, force;
	PackedFloat32Array inv_mass, seg_rest, seg_tension, rope_max;
	PackedInt32Array rope_id, seg_a, seg_b, pair_a, pair_b;
	Vector3 *P = nullptr, *Q = nullptr, *V = nullptr;
	const Vector3 *F = nullptr;
	const float *W = nullptr;
	float *ST = nullptr;
	const int32_t *RID = nullptr;
	std::vector<int> rope_start, rope_count;
	Array rings, posts;
	// settings
	double radius, spacing, stiffness_ea, mu_static, mu_kinetic, bend_stiffness;
	double contact_relax, damping, max_move_frac, floor_y, post_radius, post_friction;
	double ring_play, grab_stiffness, hold_max_tension;
	int substeps, skip, grab_index, step_count;
	bool floor_enabled;
	Vector3 gravity, grab_target;
	// results
	int contact_count = 0;
	bool hold_limited = false;
	int last_limited_step, last_limited_index;
};

// --- RopeSim.limited_move -----------------------------------------------------
Vector3 limited_move(State &s, int i, Vector3 target) {
	const int r = s.RID[i];
	if (r >= s.rope_max.size() || D(s.rope_max[r]) < s.hold_max_tension) {
		return target;
	}
	const int start = s.rope_start[r];
	const int last = start + s.rope_count[r] - 1;
	const Vector3 d = target - s.P[i];
	const int sides[2] = { -1, 1 };
	for (int side : sides) {
		const int nb = i + side;
		if (nb < start || nb > last) {
			continue;
		}
		double span_max = 0.0;
		int k = i;
		while (true) {
			const int a = std::min(k, k + side);
			span_max = std::max(span_max, D(s.ST[a - r]));
			k += side;
			if (k <= start || k >= last || s.W[k] == 0.0f) {
				break;
			}
		}
		if (span_max >= s.hold_max_tension && D(d.dot(s.P[i] - s.P[nb])) > 0.0) {
			s.hold_limited = true;
			s.last_limited_step = s.step_count;
			s.last_limited_index = i;
			return s.P[i];
		}
	}
	return target;
}

// --- RopeSim._build_contact_pairs ---------------------------------------------
void build_contact_pairs(State &s) {
	s.pair_a.clear();
	s.pair_b.clear();
	const double reach = 2.0 * s.radius + 0.04;
	const double cell = reach;
	const int n = s.pos.size();
	auto key_of = [](int cx, int cy, int cz) -> int64_t {
		return ((int64_t)(cx + 524288) << 40) | ((int64_t)(cy + 524288) << 20) | (int64_t)(cz + 524288);
	};
	std::unordered_map<int64_t, std::vector<int>> grid;
	grid.reserve(n * 2);
	std::vector<int> cxs(n), cys(n), czs(n);
	for (int i = 0; i < n; i++) {
		const Vector3 p = s.P[i];
		cxs[i] = (int)std::floor(D(p.x) / cell);
		cys[i] = (int)std::floor(D(p.y) / cell);
		czs[i] = (int)std::floor(D(p.z) / cell);
		grid[key_of(cxs[i], cys[i], czs[i])].push_back(i);
	}
	const double reach2 = reach * reach;
	for (int i = 0; i < n; i++) {
		const Vector3 p = s.P[i];
		for (int dx = -1; dx <= 1; dx++) {
			for (int dy = -1; dy <= 1; dy++) {
				for (int dz = -1; dz <= 1; dz++) {
					auto it = grid.find(key_of(cxs[i] + dx, cys[i] + dy, czs[i] + dz));
					if (it == grid.end()) {
						continue;
					}
					for (int j : it->second) {
						if (j <= i) {
							continue;
						}
						if (s.RID[i] == s.RID[j] && j - i <= s.skip) {
							continue;
						}
						if (D(p.distance_squared_to(s.P[j])) < reach2) {
							s.pair_a.push_back(i);
							s.pair_b.push_back(j);
						}
					}
				}
			}
		}
	}
}

// --- RopeSim._rope_tangent ------------------------------------------------------
Vector3 rope_tangent(State &s, int k, double t, int start, int last) {
	Vector3 here = s.P[k + 1] - s.P[k];
	if (t < 0.5 && k > start) {
		here = here.lerp(s.P[k] - s.P[k - 1], R(0.5 - t));
	} else if (t > 0.5 && k + 1 < last) {
		here = here.lerp(s.P[k + 2] - s.P[k + 1], R(t - 0.5));
	}
	return here.normalized();
}

// --- RopeSim._solve_rings ------------------------------------------------------
void solve_rings(State &s) {
	for (int ri = 0; ri < s.rings.size(); ri++) {
		Dictionary ring = s.rings[ri];
		if (!(bool)ring["active"]) {
			continue;
		}
		const Vector3 c = ring["c"];
		const int a0 = (int)ring["a"];
		const int r = s.RID[a0];
		const int start = s.rope_start[r];
		const int last = start + s.rope_count[r] - 1;
		double best = INFINITY;
		int bk = -1;
		double bt = 0.0;
		for (int k = std::max(start, a0 - 3); k <= std::min(last - 1, a0 + 3); k++) {
			const Vector3 p0 = s.P[k];
			const Vector3 p1 = s.P[k + 1];
			const Vector3 ab = p1 - p0;
			double t = D((c - p0).dot(ab)) / std::max(D(ab.length_squared()), 1e-12);
			t = std::clamp(t, 0.0, 1.0);
			const double d = D((p0 + ab * R(t)).distance_squared_to(c));
			if (d < best) {
				best = d;
				bk = k;
				bt = t;
			}
		}
		ring["a"] = bk;
		if ((bk == start && bt <= 0.0) || (bk == last - 1 && bt >= 1.0)) {
			if (best > s.radius * s.radius * 0.25) {
				ring["active"] = false;
				continue;
			}
		}
		const double wa = D(s.W[bk]);
		const double wb = D(s.W[bk + 1]);
		const double denom = wa * (1.0 - bt) * (1.0 - bt) + wb * bt * bt;
		if (denom <= 0.0) {
			continue;
		}
		Vector3 corr = c - (s.P[bk] + (s.P[bk + 1] - s.P[bk]) * R(bt));
		const double off = D(corr.length());
		if (off <= s.ring_play) {
			continue;
		}
		corr *= R((off - s.ring_play) / off);
		const Vector3 tan = rope_tangent(s, bk, bt, start, last);
		corr -= tan * corr.dot(tan);
		if (D(corr.length_squared()) < 1e-14) {
			continue;
		}
		s.P[bk] += corr * R(wa * (1.0 - bt) / denom);
		s.P[bk + 1] += corr * R(wb * bt / denom);
	}
}

// --- RopeSim._solve_contacts -----------------------------------------------------
void solve_contacts(State &s) {
	const double min_d = 2.0 * s.radius;
	s.contact_count = 0;
	const int np = s.pair_a.size();
	const int32_t *PA = s.pair_a.ptr();
	const int32_t *PB = s.pair_b.ptr();
	for (int k = 0; k < np; k++) {
		const int i = PA[k];
		const int j = PB[k];
		const Vector3 d = s.P[i] - s.P[j];
		const double l = D(d.length());
		if (l >= min_d || l < 1e-9) {
			continue;
		}
		const double wi = D(s.W[i]);
		const double wj = D(s.W[j]);
		const double wsum = wi + wj;
		if (wsum == 0.0) {
			continue;
		}
		s.contact_count += 1;
		const Vector3 nrm = d / R(l);
		const double pen = (min_d - l) * s.contact_relax;
		s.P[i] += nrm * R(pen * wi / wsum);
		s.P[j] -= nrm * R(pen * wj / wsum);
		const Vector3 rel = (s.P[i] - s.Q[i]) - (s.P[j] - s.Q[j]);
		const Vector3 tang = rel - nrm * rel.dot(nrm);
		const double lt = D(tang.length());
		if (lt < 1e-12) {
			continue;
		}
		Vector3 corr = tang;
		if (lt > s.mu_static * pen) {
			corr = tang * R(std::min(s.mu_kinetic * pen / lt, 1.0));
		}
		s.P[i] -= corr * R(wi / wsum);
		s.P[j] += corr * R(wj / wsum);
	}
}

// --- RopeSim._solve_environment --------------------------------------------------
void solve_environment(State &s) {
	const int n = s.pos.size();
	const double reach = s.post_radius + s.radius;
	const int npost = s.posts.size();
	std::vector<Vector2> posts(npost);
	for (int k = 0; k < npost; k++) {
		posts[k] = s.posts[k];
	}
	for (int i = 0; i < n; i++) {
		if (s.W[i] == 0.0f) {
			continue;
		}
		if (s.floor_enabled && D(s.P[i].y) < s.floor_y + s.radius) {
			const double pen = s.floor_y + s.radius - D(s.P[i].y);
			s.P[i].y = R(s.floor_y + s.radius);
			Vector3 dx = s.P[i] - s.Q[i];
			dx.y = 0.0f;
			const double l = D(dx.length());
			if (l > 1e-12) {
				s.P[i] -= (l < s.mu_static * pen) ? dx : dx * R(std::min(s.mu_kinetic * pen / l, 1.0));
			}
		}
		for (int k = 0; k < npost; k++) {
			const Vector2 cv = posts[k];
			const Vector2 d(R(D(s.P[i].x) - D(cv.x)), R(D(s.P[i].y) - D(cv.y)));
			const double l2 = D(d.length());
			if (l2 >= reach || l2 < 1e-9) {
				continue;
			}
			const Vector2 nrm = d / R(l2);
			const double pen2 = reach - l2;
			s.P[i].x = R(D(s.P[i].x) + D(nrm.x) * pen2);
			s.P[i].y = R(D(s.P[i].y) + D(nrm.y) * pen2);
			const Vector3 rel = s.P[i] - s.Q[i];
			const Vector3 n3(nrm.x, nrm.y, 0.0f);
			const Vector3 tang = rel - n3 * rel.dot(n3);
			const double lt = D(tang.length());
			if (lt > 1e-12) {
				s.P[i] -= (lt < s.post_friction * pen2)
						? tang
						: tang * R(std::min(s.post_friction * (s.mu_kinetic / std::max(s.mu_static, 1e-6)) * pen2 / lt, 1.0));
			}
		}
	}
}

} // namespace

// --- RopeSim.step --------------------------------------------------------------
void RopeSolverNative::step(Object *sim, double dt) {
	State s;
	s.pos = sim->get("pos");
	s.prev = sim->get("prev");
	s.vel = sim->get("vel");
	s.force = sim->get("force");
	s.inv_mass = sim->get("inv_mass");
	s.rope_id = sim->get("rope_id");
	s.seg_a = sim->get("seg_a");
	s.seg_b = sim->get("seg_b");
	s.seg_rest = sim->get("seg_rest");
	s.seg_tension = sim->get("seg_tension");
	s.rope_max = sim->get("rope_max");
	s.rings = sim->get("rings");
	s.posts = sim->get("posts");
	Array ropes = sim->get("ropes");
	for (int k = 0; k < ropes.size(); k++) {
		Dictionary rd = ropes[k];
		s.rope_start.push_back((int)rd["start"]);
		s.rope_count.push_back((int)rd["count"]);
	}
	s.radius = sim->get("radius");
	s.spacing = sim->get("spacing");
	s.stiffness_ea = sim->get("stiffness_ea");
	s.mu_static = sim->get("mu_static");
	s.mu_kinetic = sim->get("mu_kinetic");
	s.bend_stiffness = sim->get("bend_stiffness");
	s.contact_relax = sim->get("contact_relax");
	s.damping = sim->get("damping");
	s.max_move_frac = sim->get("max_move_frac");
	s.floor_y = sim->get("floor_y");
	s.post_radius = sim->get("post_radius");
	s.post_friction = sim->get("post_friction");
	s.ring_play = sim->get("ring_play");
	s.grab_stiffness = sim->get("grab_stiffness");
	s.hold_max_tension = sim->get("hold_max_tension");
	s.substeps = sim->get("substeps");
	s.skip = sim->get("_skip");
	s.grab_index = sim->get("grab_index");
	s.floor_enabled = sim->get("floor_enabled");
	s.gravity = sim->get("gravity");
	s.grab_target = sim->get("grab_target");
	s.last_limited_step = sim->get("last_limited_step");
	s.last_limited_index = sim->get("last_limited_index");

	s.hold_limited = false;
	s.step_count = (int)sim->get("step_count") + 1;

	s.P = s.pos.ptrw();
	s.Q = s.prev.ptrw();
	s.V = s.vel.ptrw();
	s.F = s.force.ptr();
	s.W = s.inv_mass.ptr();
	s.ST = s.seg_tension.ptrw();
	s.RID = s.rope_id.ptr();

	build_contact_pairs(s);

	const double h = dt / s.substeps;
	const int n = s.pos.size();
	const int ns = s.seg_a.size();
	const double alpha = (s.spacing / s.stiffness_ea) / (h * h);
	std::vector<float> force_acc(ns, 0.0f);
	const int32_t *SA = s.seg_a.ptr();
	const int32_t *SB = s.seg_b.ptr();
	const float *SR = s.seg_rest.ptr();

	for (int sub = 0; sub < s.substeps; sub++) {
		// predict
		for (int i = 0; i < n; i++) {
			const double w = D(s.W[i]);
			if (w == 0.0) {
				s.Q[i] = s.P[i];
				continue;
			}
			s.V[i] += (s.gravity + s.F[i] * R(w)) * R(h);
			Vector3 mv = s.V[i] * R(h);
			const double lim = s.radius * s.max_move_frac;
			if (D(mv.length_squared()) > lim * lim) {
				mv = mv.normalized() * R(lim);
				s.V[i] = mv / R(h);
			}
			s.Q[i] = s.P[i];
			s.P[i] += mv;
		}
		// mouse grab: soft positional spring
		if (s.grab_index >= 0) {
			s.P[s.grab_index] = limited_move(s, s.grab_index, s.P[s.grab_index].lerp(s.grab_target, R(s.grab_stiffness)));
		}
		// distance constraints, alternating sweep direction
		const bool forward = (sub % 2) == 0;
		for (int k = 0; k < ns; k++) {
			const int c = forward ? k : ns - 1 - k;
			const int ia = SA[c];
			const int ib = SB[c];
			const double wa = D(s.W[ia]);
			const double wb = D(s.W[ib]);
			const double wsum = wa + wb;
			if (wsum == 0.0) {
				continue;
			}
			const Vector3 d = s.P[ib] - s.P[ia];
			const double l = D(d.length());
			if (l < 1e-9) {
				continue;
			}
			const double cval = l - D(SR[c]);
			const double dl = -cval / (wsum + alpha);
			const Vector3 corr = d / R(l) * R(dl);
			s.P[ia] -= corr * R(wa);
			s.P[ib] += corr * R(wb);
			force_acc[c] = (float)(D(force_acc[c]) + (-dl));
		}
		// bending (momentum-conserving)
		if (s.bend_stiffness > 0.0) {
			for (size_t r = 0; r < s.rope_start.size(); r++) {
				const int st = s.rope_start[r];
				const int cnt = s.rope_count[r];
				for (int i = st + 1; i < st + cnt - 1; i++) {
					const double w0 = D(s.W[i - 1]);
					const double w1 = D(s.W[i]);
					const double w2 = D(s.W[i + 1]);
					const double wsum = w1 + 0.25 * (w0 + w2);
					if (wsum == 0.0) {
						continue;
					}
					const Vector3 dlt = ((s.P[i - 1] + s.P[i + 1]) * R(0.5) - s.P[i]) * R(s.bend_stiffness) / R(wsum);
					s.P[i] += dlt * R(w1);
					s.P[i - 1] -= dlt * R(0.5 * w0);
					s.P[i + 1] -= dlt * R(0.5 * w2);
				}
			}
		}
		if (!s.rings.is_empty()) {
			solve_rings(s);
		}
		solve_contacts(s);
		if (s.floor_enabled || !s.posts.is_empty()) {
			solve_environment(s);
		}
		// velocities
		for (int i = 0; i < n; i++) {
			if (s.W[i] == 0.0f) {
				s.V[i] = Vector3();
				continue;
			}
			s.V[i] = (s.P[i] - s.Q[i]) / R(h) * R(s.damping);
		}
	}
	// tension = constraint force, averaged over substeps
	for (int c = 0; c < ns; c++) {
		const double t = std::max(0.0, D(force_acc[c]) / (s.substeps * h * h));
		const double from = D(s.ST[c]);
		s.ST[c] = (float)(from + 0.15 * (t - from));
	}
	const int nr = (int)s.rope_start.size();
	s.rope_max.resize(nr);
	s.rope_max.fill(0.0f);
	float *RM = s.rope_max.ptrw();
	for (int c = 0; c < ns; c++) {
		const int r = s.RID[SA[c]];
		RM[r] = (float)std::max(D(RM[r]), D(s.ST[c]));
	}

	sim->set("pos", s.pos);
	sim->set("prev", s.prev);
	sim->set("vel", s.vel);
	sim->set("seg_tension", s.seg_tension);
	sim->set("rope_max", s.rope_max);
	sim->set("pair_a", s.pair_a);
	sim->set("pair_b", s.pair_b);
	sim->set("contact_count", s.contact_count);
	sim->set("hold_limited", s.hold_limited);
	sim->set("step_count", s.step_count);
	sim->set("last_limited_step", s.last_limited_step);
	sim->set("last_limited_index", s.last_limited_index);
}
