class_name Enemy extends Character

const MAX_SPEED: float = 65.0
const MIN_SPEED: float = 35.0

# Genuinely per-instance, so a SCREAMING var bounded by the MIN_/MAX_ pair.
var SPEED: float = randf_range(MIN_SPEED, MAX_SPEED)
var c_health: int = 30


func _physics_process(delta: float) -> void:
	super(delta)
	if knockback_buffer_time > 0:
		return
	velocity.x = SPEED * c_direction


func take_damage(damage: int, direction: Direction) -> void:
	c_health -= damage
	knockback_buffer_time = KNOCKBACK_BUFFER_TIME
	velocity.x = 40.0 * direction
	if c_health <= 0:
		Global.report_enemy_died(self)
		queue_free()
