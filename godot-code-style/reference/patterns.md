# The patterns

The recurring decisions, in full. Each one exists because Godot offers two or more
ways to do the thing and mixing them makes a codebase unreadable.

## 1. Signals

Declare with typed arguments. A signal nothing emits is deleted, not silenced — an
`unused_signal` warning is a dead declaration, and this style has no way to suppress
it.

```gdscript
signal enemy_died(enemy_node: Enemy)
```

### Emit through a typed method

**`emit()` is varargs, so it is not type-checked.** A declared signal signature does
nothing for the compiler. Measured against Godot 4.8 — both of these compile clean:

```gdscript
signal thing_happened(node: Sprite2D)


func direct_wrong_type() -> void:
	thing_happened.emit("a string, not a Sprite2D")


func direct_wrong_count() -> void:
	thing_happened.emit()
```

Runtime is barely better. The mismatch is reported only when a listener is connected,
and then only as a non-fatal error that execution continues past:

```
ERROR: Error calling from signal 'thing_happened' to callable:
'GDScript::<anonymous lambda>': Cannot convert argument 1 from String to Object.
```

With **no listener connected it is entirely silent** — no compile error, no runtime
error, nothing. A signal nobody has wired up yet is exactly when you would most like
to be told.

So every signal gets a typed emitter, and callers call that:

```gdscript
signal enemy_died(enemy_node: Enemy)


func report_enemy_died(enemy_node: Enemy) -> void:
	enemy_died.emit(enemy_node)
```

The same mistake is now a parse error, at load, with the argument named:

```
Invalid argument for "report_enemy_died()" function:
argument 1 should be "Enemy" but is "String".
```

One unchecked varargs hop remains, on one line, inside the class that owns the signal.
Everything upstream of it is checked like any other call.

**For an autoload signal this is mandatory, not a preference.** `unused_signal` counts
uses inside the declaring class only, so an autoload signal emitted from elsewhere
warns, and there is no suppression to reach for. Callers write
`Global.report_enemy_died(self)`. Measured: the direct `Global.enemy_died.emit(self)`
does not compile.

`connect` returns a value, and `return_value_discarded` is an error in this style.
Assign it to a typed `_`-prefixed throwaway, declared once per scope and reused:

```gdscript
	var _error: int = animation.animation_finished.connect(func(_anim: StringName) -> void: force_state(State.idle))
	_error = reload_timer.timeout.connect(func() -> void: reload())
```

**The type is `int`, not `Error`.** `connect` is declared as returning `int`, and
annotating the throwaway as `Error` fires `int_as_enum_without_cast`. Measured against
Godot 4.8.

`move_and_slide()` gets the same treatment: `var _collided: bool = move_and_slide()`.

Connect with an **inline lambda**, in `_ready`. Editor-generated `_on_<signal>`
handler methods do not appear in this style — they scatter the reaction away from the
wiring and the editor silently owns the connection.

```gdscript
	var _error: int = self.area_entered.connect(
		func(area: Area2D) -> void:
			var hitbox: HitBox = area as HitBox
			if !hitbox or parent_hit_box == hitbox:
				return
			take_hit(hitbox)
	)
```

One-shot self-cleanup is a lambda too, so every connection reads the same way:

```gdscript
	_error = audio_player.finished.connect(func() -> void: audio_player.queue_free())
```

## 2. The buffer / decay pattern

Cooldowns, i-frames, recoil, knockback, input buffers. All of them are a `float` of
seconds, decayed every frame, treated as active while positive.

```gdscript
	jump_block_time = maxf(0.0, jump_block_time - delta)
```

```gdscript
	if knockback_buffer_time > 0:
		return
```

To trigger one, set it to its `*_BUFFER_TIME` const. Prefer this over a `Timer` node
for anything that is checked per frame: the value is inspectable, serialisable, and
costs no node.

## 3. `await` for a delay inside a function

Two forms, no third.

```gdscript
	await animation_player.animation_finished
	await Global.camera.slow_down_time().finished
```

```gdscript
	await get_tree().create_timer(0.1).timeout
```

Never build a `Timer` just to wait inside a function that is already running.

**After every `await`, the node may have left the tree.** The function resumes on a later
frame, and nothing stops the scene from removing `self` in between. `get_tree()` then
returns null. Check before touching the tree again:

```gdscript
	await get_tree().create_timer(0.4).timeout
	if !is_inside_tree():
		return
```

This is the error that survives review, because it only fires when the timing lines
up. Any `await` followed by a node access needs the guard in game code. A gdUnit4
suite or a self-test harness stays in the tree while it waits, so it carries none.

`is_instance_valid(self)` is not the guard. Measured on 4.8: a function whose node was
freed never resumes at all, and a removed node still counts as valid. Use
`is_instance_valid(other)` for a different node you held across the `await`; that one
can be freed.

## 4. The ad-hoc `Timer`

For a delay that must outlive the call — a fuse, a projectile lifetime, a body that
fades before it frees — create a local `Timer`, one per delay. A delay checked every
tick, such as a spawn interval, is a countdown (2) instead.

Never an `await` in its place. A function that awaits is a coroutine, and with
`missing_await` at 2 every caller has to await it too, which makes the caller wait
out the delay. Measured on a 96-script project: a `die()` that awaited its death
delay failed four call sites, and awaiting it would have held `take_damage` open
until the body was gone.

```gdscript
	var fuse: Timer = Timer.new()
	fuse.autostart = true
	fuse.one_shot = true
	fuse.wait_time = 3.0
	var _error: int = fuse.timeout.connect(func() -> void: explode())
	add_child(fuse)
```

Do not put these in the scene tree as editor `Timer` nodes. A timer that exists for
three seconds should not be visible in the scene forever.

## 5. Reaching another system

This section is about reaching a node you did not create. A node you create in code
is not a lookup — `instantiate()` and `.new()` hand you the reference directly, and
you keep it in a typed local or member. That is always allowed.

```gdscript
	var instance: Enemy = ENEMY_SCENE.instantiate()
	Global.world.call_deferred(&"add_child", instance)
```

For a node someone else placed, there are three approved ways to get a reference.
There is no fourth.

**In-scene: an `@export` node reference.** The scene author drags the node into the
slot. Moving or renaming the node in the scene tree re-links the slot automatically.

```gdscript
@export_category("Nodes")
@export var animation: AnimationPlayer
@export var spider: Spider
```

**Cross-scene: the global-state autoload.** One autoload holds shared world and UI
references. Each owner registers itself in its own `_ready`; nobody searches for it.

```gdscript
func _ready() -> void:
	Global.register_world(self)
```

```gdscript
	Global.world.call_deferred(&"add_child", gold_instance)
```

**Handed in by the code that made it.** A spawner that instantiates a node keeps its
own reference, or passes it on through a typed method or signal parameter.

A script never picks a node out of the tree by where it sits. Not `$Path/To/Node`,
not `%UniqueName`, not `get_node(...)`, not `has_node(...)`, not `find_child(...)` or
`find_children(...)`, not `get_child(0)`, not a `NodePath(...)` literal, and not an
`@onready` wrapping any of them. A position is a copy of the scene tree pasted into a
script. Move the node in the editor and the script breaks silently at run time, not at
compile time. The `@export` slot and the autoload registration both survive the move.

`get_children()` is fine. Iterating every child you own picks nothing by position, so
nothing breaks when the order changes:

```gdscript
	for child: Control in self.get_children():
		child.visible = false
```

`get_child(0)` is not fine. It is a path with a number instead of a name.

`self.owner` stays legal for a child script reaching the character it belongs to,
for `name` and other `Node` properties only, never a method. See the base-class rule below.

## 6. Assertions

Because a node reference can only enter a script through `@export`, and an unset
`@export` is a silent `null`, every one of them is asserted in `_ready`. This is the
test that replaces the compile error a scene path would never have given you.

Every `@export` **node or resource** reference is asserted in `_ready`, one message
shape:

```gdscript
	assert(animation, "grenade.gd - @export animation is not set in the editor on: " + self.name)
```

Filename, then `@export <name> is not set in the editor on: `, then `self.name` (or
`self.owner.name` for a child-node script). Class-level invariants are asserted in
`_init` instead.

Value exports are not asserted. `@export var budget: int = 10` has a default, and
`assert(budget)` rejects a legitimate zero. Assert what can be silently null: node
references, `PackedScene`s, and arrays that must not be empty
(`assert(!spawn_points.is_empty(), ...)`).

`self.owner.name` is safe — `Node` has a `name`. `self.owner.take_damage(...)` is not.
See the base-class rule under scene composition below.

## 7. Config data

Look-up and config data lives in plain `Dictionary` members and `const Dictionary`
blobs. Custom `Resource` subclasses are not used.

```gdscript
const MAGNUM_1: Dictionary = {
	"background": Background.blue,
	"icon": Icon.bow,
	"title_label": "Magnum",
	"packed_scene": preload("res://scenes/weapons/magnum_weapon.tscn")
}
```

A dictionary value is a `Variant`. Read it into an **explicitly typed local** first,
then use that. The declaration is where the type is asserted, so no `as` cast and no
suppression is needed.

```gdscript
	var background: Background = card["background"]
	set_background(background)
```

Never pass `card["background"]` straight into a call. That is the `unsafe_call_argument`
warning, and the fix is always the named local above.

### The boundary rule

A `Variant` travels **exactly one hop**. The blob is indexed in one function, which
writes typed fields, and nothing else in the class ever indexes it again.

```gdscript
func apply_config(card: Dictionary) -> void:
	var background: Background = card["background"]
	var icon: Icon = card["icon"]
	var title: String = card["title_label"]
	var scene: PackedScene = card["packed_scene"]

	set_background(background)
	set_icon(icon)
	title_label.text = title
	weapon_scene = scene
```

Every other method reads the typed fields. If two functions index the same dictionary,
the boundary has leaked and the class needs the extra fields.

Be honest about the trade. A custom `Resource` would be typed end to end and would not
need this function at all. It is banned because it adds a second place where game data
lives, a `.tres` file per instance, and an editor round-trip for every change. The
boundary function is the price of keeping data in code.

Runtime look-up tables are the same idea built at load: a sound name → `AudioStream`
dictionary, or a `State` → `Array[AudioStream]` map picked from at random.

```gdscript
	var sounds: Array[AudioStream] = sfx[c_state]
	var sound: AudioStream = sounds[randi() % sounds.size()]
```

## 8. Branching

`if` / `elif` / `else`. `match` does not appear. Guard clauses go at the top, and
negation is `!`. `gdformat` puts each `return` on its own line.

```gdscript
	if !target:
		return
```

```gdscript
func set_state(state: State) -> void:
	if BLOCKED_STATES.has(c_state):
		return
```

A guard may also refuse a change to the state it already holds:

```gdscript
	if BLOCKED_STATES.has(c_state) or state == c_state:
		return
```

A ladder that only picks a value per enum member is not branching, it is data. It
is a `const Dictionary`, read into a typed local, and gdlint's six-return limit
keeps it that way:

```gdscript
const DAMAGE_STEPS: Dictionary[UpgradeTree.Unit, float] = {
	UpgradeTree.Unit.assault: ASSAULT_DAMAGE_STEP,
	UpgradeTree.Unit.sniper: SNIPER_DAMAGE_STEP,
}


func damage_step(unit: UpgradeTree.Unit) -> float:
	var step: float = DAMAGE_STEPS.get(unit, 0.0)
	return step
```

A ladder that builds a different class per branch stays a ladder, so each `new()`
stays typed. It assigns one typed local and returns once:

```gdscript
func _new_unit(unit_class: StringName) -> Units:
	var unit: Units = null
	if unit_class == &"Assault":
		unit = Assault.new()
	elif unit_class == &"Sniper":
		unit = Sniper.new()
	else:
		unit = SquadLeader.new()
	return unit
```

## `_physics_process` vs `_process`

| Kind of logic | Callback |
|---|---|
| character and projectile movement, collisions | `_physics_process(delta: float)` |
| a camera following a physics body | `_physics_process(delta: float)`, on the clock of what it follows |
| UI, timers, visual effects, day/night | `_process(delta: float)` |

Both take a typed `delta` and decay their buffers with it.

## Input

Read actions by name. Keep the action set small and named after the physical control,
so the binding can change without touching code.

```gdscript
	if Input.is_action_just_pressed(&"button_a"):
```

In-scene, per-frame input is read inside the process loop. Global and menu-level input
goes through overrides instead: `_unhandled_input` for application-wide controls,
`_input` on a screen script for that screen's navigation.

```gdscript
	if event.is_action_pressed(&"button_select"):
		get_tree().quit()
```

## `call_deferred`

For a cross-object call that must land after the current frame — re-parenting a
freshly instantiated node, refreshing a UI element after the value behind it changed.

```gdscript
	Global.world.call_deferred(&"add_child", gold_instance)
```

```gdscript
	Global.bullet_bar.call_deferred(&"update_bullets")
```

## `queue_free` and cleanup

Self-removal is `queue_free()`. One-shot resources clean themselves up by connecting
their own `finished` signal.

```gdscript
func remove() -> void:
	queue_free()
```

```gdscript
	_error = audio_player.finished.connect(func() -> void: audio_player.queue_free())
```

## Tweens

Build with `create_tween()` on the node, or `get_tree().create_tween()`. Chain with
`tween_property(...)` plus `.set_ease(...)`, `.set_trans(...)`, `.set_delay(...)`.
Parallel tracks use `.set_parallel(true)`.

```gdscript
	var tween: Tween = get_tree().create_tween().set_parallel(true)
	var _step: PropertyTweener = tween.tween_property(number, "position:y", number.position.y - 20, 0.3).set_ease(
		Tween.EaseType.EASE_OUT
	)
```

Every tween call returns a tweener or the tween itself. Chain it, or keep it in a
typed `_`-prefixed throwaway, because `return_value_discarded` is an error.

Store a long-running tween in a member and `kill()` the previous one before starting
its replacement. To wait for a tween, `await` its `.finished`.

## `preload` vs `load`

- `preload(...)` for anything known at compile time, always into a `const`:
  `const BULLET_SCENE: PackedScene`, a `FontFile`.
- `load(...)` only for a path discovered at runtime — scanning a directory into a
  dictionary at startup, for instance.

## Randomness

Global `randf_range` / `randi` / `randi_range` for one-off randomness: pitch jitter,
spread, damage variance, spawn intervals.

```gdscript
	audio_player.pitch_scale = pitch_scale if pitch_scale != 0 else 1.0 + randf_range(-0.4, 0.4)
```

Instantiate a `RandomNumberGenerator` only when a **separate stream** is genuinely
needed, such as camera shake noise that must not perturb gameplay rolls.

```gdscript
@onready var rand: RandomNumberGenerator = RandomNumberGenerator.new()
```

## Math

Use the built-ins. Do not write math helpers.

- `lerpf` for interpolation.
- `clampf` / `clampi` for bounds.
- `maxf(0.0, v - delta)` for buffer decay.
- `Vector2` for positions and sizes — never `Vector2i`.

One vector type means no int/float conversion at any boundary. Godot's own
APIs — `position`, `Vector2.lerp`, the physics calls — are all `Vector2`. Mixing the
two forces casts and rounding bugs.

## Error output

`printerr` for genuine runtime errors: invariant violations, a missing required
method, unreachable state. The one other use is a test harness reporting a failure
(`SKILL.md`, the test rule).

```gdscript
	printerr("Spawner: " + self.name + " ran out of spawn points with budget left.")
```

`print(...)` is a temporary field-debugging tool and does not survive into a commit.

## Scene composition

**Directional node.** A character with a flip-able sprite gets an
`@export var directional: Node2D` holding the sprite. Flip by negating Y scale and
rotating 180°, so children keep their upright orientation.

```gdscript
	directional.scale.y = -1
	directional.rotation_degrees = 180
```

**HitBox / HurtBox pair.** Combat is two `Area2D`s. The attacker's `HitBox` deals
damage on `area_entered`; the victim's `HurtBox` receives it and forwards it to the
character it belongs to.

That forward must **not** go through `owner`. `owner` is typed `Node`, so
`self.owner.take_damage(...)` is `unsafe_method_access` with no legal fix. Give
everything damageable a shared base class, and let the HurtBox hold a typed export:

```gdscript
class_name Character extends CharacterBody2D


func take_damage(_damage: int, _direction: Direction) -> void:
	pass
```

```gdscript
class_name HurtBox extends Area2D

@export_category("Nodes")
@export var character: Character


func _ready() -> void:
	assert(character, "hurt_box.gd - @export character is not set in the editor on: " + self.name)
	var _error: int = self.area_entered.connect(
		func(area: Area2D) -> void:
			var hitbox: HitBox = area as HitBox
			if !hitbox:
				return
			if hitbox.character == character:
				return
			if hitbox.character is Enemy and character is Enemy:
				return
			character.take_damage(hitbox.damage, hitbox.character.c_direction)
	)
```

`area_entered` hands over any `Area2D`, so the lambda takes `Area2D` and the `as` cast
is where `HitBox` is asserted. A lambda typed `HitBox` compiles and then raises at
runtime on the first other area that enters.

The base method has a `pass` body because `@abstract` is not used, and its parameters
take a leading `_` because a `pass` body never reads them. The assert is what
catches a missing wiring, so the old "owner has no take_damage method" `printerr` is
no longer needed — the type system already knows it does.

This is the general shape. Whenever a family of nodes shares an interface, the
interface is a base class with `pass` bodies, not a duck-typed call through `Node`.

**Weapon slot.** An equipping character holds a `Weapon` instantiated from an
`@export var weapon_scene: PackedScene` custom setter, then re-parented under the
`directional` node.

**`_setup()` template hook.** When a base class's `_ready` exists only to give
subclasses a wiring point, route it through an overridable `_setup()` with a `pass`
body. Use this only where a hierarchy actually needs it.

```gdscript
func _ready() -> void:
	_setup()


func _setup() -> void:
	pass
```

The hook is **not** called `_on_ready`. This style bans every `func _on_*` name, and a
hook that reads like a signal handler defeats the point of the ban.

## Script archetypes

| Kind | Shape |
|---|---|
| **Autoload** | no `class_name`; `extends Node`; the only holder of cross-scene node refs and cross-scene signals |
| **UI** | `Control` subclass; typed `for` over `get_children()`, never `get_child(i)`; `@export` refs asserted; a displayed value eases toward the real one with `move_toward` in `_process` |
| **Projectile** | `Area2D`; plain `var direction: int` and `damage` set externally, `direction` asserted in `_ready`; lifetime a `const` fed to a local one-shot `Timer` |
| **Spawner** | `_`-prefixed private state; `@onready` index arrays derived from per-level `@export` arrays |
| **Throwable** | `RigidBody2D`; throw plus a one-shot `Timer` fuse; `explode()` and a `remove()` that calls `queue_free()` |
