extends Node
## Opt-in development probe for the Lab's explicit pause-all-game-audio policy.

var _tone: AudioStreamPlayer
var _shown_at := -1.0
var _paused_position := 0.0
var _resumed_at := -1.0
var _resume_position := 0.0
var _baseline_passed := false
var _pause_passed := false
var _dismissed := false
var _finished := false

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var wave := AudioStreamWAV.new()
	wave.format = AudioStreamWAV.FORMAT_16_BITS
	wave.mix_rate = 48000
	wave.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wave.loop_end = 480000
	var samples := PackedByteArray()
	samples.resize(960000)
	for i in range(480000):
		var sample := int(sin(float(i) * TAU * 440.0 / 48000.0) * 3276.0)
		samples.encode_s16(i * 2, sample)
	wave.data = samples
	_tone = AudioStreamPlayer.new()
	_tone.process_mode = Node.PROCESS_MODE_PAUSABLE
	_tone.stream = wave
	add_child(_tone)
	_tone.play()

func _process(_delta: float) -> void:
	if _finished:
		return
	var position := _tone.get_playback_position()
	var peak_db := AudioServer.get_bus_peak_volume_left_db(0, 0)
	if not _baseline_passed and position > 0.2 and peak_db > -50.0:
		_baseline_passed = true
		print("NUXIE_GAME_AUDIO baseline position=", position, " peakDb=", peak_db)
		_finished = true
		_tone.stop()
