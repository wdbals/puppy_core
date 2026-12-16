extends Node
## Optional singleton for music, ambience, non-spatial effects, and one-shot 2D/3D audio.

signal bus_volume_changed(bus_name: AudioEnums.BusName, volume: float)
signal sound_played(sound_name: String, sound_type: AudioEnums.SoundType)
signal music_changed(music_name: String)
signal music_stopped
signal music_finished

class MusicFade:
	signal completed

	var tween: Tween


@export var config: PuppyAudioConfig

const SILENT_GAIN := 0.0001

var _current_music: AudioStreamPlayer
var _outgoing_music: AudioStreamPlayer
var _ambience_sources: Dictionary[AudioStreamPlayer, AudioStream] = {}
var _current_ambience: AudioStreamPlayer
var _ambience_fade: Tween
var _sound_players: Array[AudioStreamPlayer] = []
var _sound_2d_players: Array[AudioStreamPlayer2D] = []
var _sound_3d_players: Array[AudioStreamPlayer3D] = []
var _pending_sounds: Dictionary[Node, Callable] = {}
var _music_fade: MusicFade
var _music_request := 0
var _music_stop_pending := false
var _pre_pause_volume := -1.0

var current_music_name := "":
	set(value):
		current_music_name = value
		music_changed.emit(value)


func _ready() -> void:
	_ensure_config()
	create_sound_pool()
	setup_audio_buses()


func _exit_tree() -> void:
	_begin_music_request()


## Creates missing buses as a runtime fallback. Existing project buses keep their
## authored or user-configured volume and mute state.
func setup_audio_buses() -> void:
	_ensure_config()
	for bus_name in config.fallback_bus_volumes:
		var bus_index := AudioServer.get_bus_index(bus_name)
		if bus_index != -1:
			continue

		if OS.is_debug_build():
			push_warning(
				"Missing audio bus '%s'. Add it to the project's AudioBusLayout." %
				bus_name
			)

		bus_index = AudioServer.get_bus_count()
		AudioServer.add_bus(bus_index)
		AudioServer.set_bus_name(bus_index, bus_name)
		var volume := float(config.fallback_bus_volumes[bus_name])
		AudioServer.set_bus_volume_db(bus_index, linear_to_db(volume))
		AudioServer.set_bus_mute(
			bus_index,
			StringName(bus_name) in config.fallback_muted_buses
		)


## Creates the initial pool used by non-spatial sound effects.
func create_sound_pool() -> void:
	_ensure_config()
	var target_size := mini(config.sound_pool_size, config.sound_pool_limit)
	for _index in maxi(target_size - _sound_players.size(), 0):
		_sound_players.append(_create_sound_player())


## Crossfades to the new track. A duration of zero switches immediately.
func play_music(
	music_stream: AudioStream,
	music_name: String = "",
	fade_duration: float = -1.0
) -> void:
	if not music_stream:
		return
	_ensure_config()
	if fade_duration < 0.0:
		fade_duration = config.music_fade_duration
	var keep_current := _is_playing_music_stream(_current_music, music_stream)
	if keep_current and not _music_stop_pending:
		return

	var request := _begin_music_request()
	if not keep_current:
		_select_music_player(music_stream)
		if not _is_playing_music_stream(_current_music, music_stream):
			_current_music.stream = music_stream
			_current_music.volume_linear = SILENT_GAIN if fade_duration > 0.0 else 1.0
			_current_music.play()

	if fade_duration <= 0.0:
		_clear_music_player(_outgoing_music)
		_current_music.volume_linear = 1.0
	if not keep_current:
		current_music_name = music_name
	if request == _music_request and fade_duration > 0.0:
		await _fade_to_current_music(request, fade_duration)


func stop_music(fade_duration: float = -1.0) -> void:
	_ensure_config()
	if fade_duration < 0.0:
		fade_duration = config.music_fade_duration
	var request := _begin_music_request()
	if not _current_music:
		return

	if is_music_playing() and fade_duration > 0.0:
		_music_stop_pending = true
		await _fade_music_to(SILENT_GAIN, fade_duration)
		if request != _music_request:
			return
	_music_stop_pending = false
	_stop_music_players()
	current_music_name = ""
	if request == _music_request:
		music_stopped.emit()


func fade_out_music(duration: float) -> void:
	var request := _begin_music_request()
	if _current_music:
		await _fade_music_to(SILENT_GAIN, duration)
		if request == _music_request:
			_clear_music_player(_outgoing_music)


func fade_in_music(duration: float) -> void:
	var request := _begin_music_request()
	if _current_music:
		_current_music.volume_linear = SILENT_GAIN
		await _fade_to_current_music(request, duration)


func _select_music_player(stream: AudioStream) -> void:
	if not _current_music:
		_current_music = _create_music_player()
		return
	if not _outgoing_music:
		if _current_music.playing:
			_outgoing_music = _current_music
			_current_music = _create_music_player()
		return

	# Reuse a track that's still playing, or free the quieter player for a third track.
	if _is_playing_music_stream(_outgoing_music, stream) or (
		_current_music.playing and (
			not _outgoing_music.playing
			or _current_music.volume_linear >= _outgoing_music.volume_linear
		)
	):
		var previous := _current_music
		_current_music = _outgoing_music
		_outgoing_music = previous


func _create_music_player() -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.bus = &"Music"
	player.process_mode = Node.PROCESS_MODE_ALWAYS
	player.finished.connect(_on_music_finished.bind(player))
	add_child(player)
	return player


func _is_playing_music_stream(player: AudioStreamPlayer, stream: AudioStream) -> bool:
	return player != null and player.stream == stream and player.playing


func _stop_music_players() -> void:
	_clear_music_player(_current_music)
	_clear_music_player(_outgoing_music)


func _clear_music_player(player: AudioStreamPlayer) -> void:
	if player:
		player.stop()
		player.stream = null


func _fade_to_current_music(request: int, duration: float) -> void:
	await _fade_music_to(1.0, duration)
	if request == _music_request:
		_clear_music_player(_outgoing_music)


func _begin_music_request() -> int:
	_music_request += 1
	_music_stop_pending = false
	if _music_fade:
		var cancelled := _music_fade
		_music_fade = null
		cancelled.tween.kill()
		cancelled.tween = null
		# Resume callers once the replacement request has updated playback state.
		_on_cancelled_fade.call_deferred(cancelled)
	return _music_request


func _fade_music_to(gain: float, duration: float) -> void:
	if duration <= 0.0:
		_current_music.volume_linear = gain
		return

	var fade := MusicFade.new()
	fade.tween = create_tween().set_pause_mode(Tween.TWEEN_PAUSE_PROCESS).set_parallel()
	_music_fade = fade
	fade.tween.tween_property(_current_music, "volume_linear", gain, duration)
	if _outgoing_music and _outgoing_music.playing:
		fade.tween.tween_property(_outgoing_music, "volume_linear", SILENT_GAIN, duration)
	fade.tween.finished.connect(_on_music_fade_finished.bind(fade), CONNECT_ONE_SHOT)
	await fade.completed


func _on_music_fade_finished(fade: MusicFade) -> void:
	_music_fade = null
	fade.tween = null
	fade.completed.emit()


func _on_cancelled_fade(fade: MusicFade) -> void:
	fade.completed.emit()


## Crossfades to an ambience track. Ogg Vorbis streams loop automatically.
## Repeated calls with the current stream keep its playback position.
func play_ambience(stream: AudioStream, fade_duration: float = -1.0) -> void:
	if not stream:
		return
	var player := _select_ambience_player(stream)
	if player == _current_ambience and player.playing and _ambience_sources[player] == stream:
		return

	var started := not player.playing or _ambience_sources[player] != stream
	if started:
		var playback_stream := stream
		if stream is AudioStreamOggVorbis and not stream.loop:
			var loop_stream := stream.duplicate() as AudioStreamOggVorbis
			loop_stream.loop = true
			playback_stream = loop_stream
		player.stream = playback_stream
		player.volume_linear = SILENT_GAIN
		_ambience_sources[player] = stream
		player.play()
	_transition_ambience(player, fade_duration)
	if started:
		_emit_sound_played(stream, AudioEnums.BusName.AMBIENCE)


## Fades out all active ambience tracks. A duration of zero stops them immediately.
func stop_ambience(fade_duration: float = -1.0) -> void:
	_transition_ambience(null, fade_duration)


func _select_ambience_player(stream: AudioStream) -> AudioStreamPlayer:
	var quietest: AudioStreamPlayer = null
	for player in _ambience_sources:
		if player.playing and _ambience_sources[player] == stream:
			return player
		if not quietest or not player.playing or (
			quietest.playing and player.volume_linear < quietest.volume_linear
		):
			quietest = player
	if quietest and (not quietest.playing or _ambience_sources.size() == 2):
		return quietest

	var player := AudioStreamPlayer.new()
	player.bus = &"Ambience"
	player.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(player)
	return player


func _transition_ambience(target: AudioStreamPlayer, duration: float) -> void:
	if _ambience_fade:
		_ambience_fade.kill()
		_ambience_fade = null
	_current_ambience = target
	_ensure_config()
	if duration < 0.0:
		duration = config.ambience_fade_duration
	if duration == 0.0:
		if target:
			target.volume_linear = 1.0
		_finish_ambience_transition()
		return

	for player in _ambience_sources:
		if not player.playing:
			continue
		if not _ambience_fade:
			_ambience_fade = create_tween().set_pause_mode(Tween.TWEEN_PAUSE_PROCESS).set_parallel()
		var gain := 1.0 if player == target else SILENT_GAIN
		_ambience_fade.tween_property(player, "volume_linear", gain, duration)
	if _ambience_fade:
		_ambience_fade.finished.connect(_finish_ambience_transition, CONNECT_ONE_SHOT)
	else:
		_finish_ambience_transition()


func _finish_ambience_transition() -> void:
	_ambience_fade = null
	for player in _ambience_sources:
		if player != _current_ambience:
			player.stop()
			player.stream = null
			_ambience_sources[player] = null


## Plays a non-spatial sound from the reusable player pool. Returns null when full.
func play_sound(
	sound_stream: AudioStream,
	bus: AudioEnums.BusName = AudioEnums.BusName.SFX
) -> AudioStreamPlayer:
	if not sound_stream:
		return null
	var player := get_available_sound_player(bus)
	if not player:
		return null
	player.stream = sound_stream
	player.bus = _get_bus_name_from_enum(bus)
	_start_sound_player(player, bus)
	return player


## Plays a one-shot sound at a world-space 2D position.
## The returned pooled player is valid for this playback only. Returns null when full.
func play_sound_2d(
	sound_stream: AudioStream,
	position: Vector2,
	bus: AudioEnums.BusName = AudioEnums.BusName.SFX,
	max_distance: float = -1.0,
	attenuation: float = -1.0
) -> AudioStreamPlayer2D:
	if not sound_stream:
		return null
	_ensure_config()
	var player := _find_sound_player(
		_sound_2d_players, bus, config.spatial_2d_pool_limit
	) as AudioStreamPlayer2D
	if not player:
		if _sound_2d_players.size() >= config.spatial_2d_pool_limit:
			return null
		player = AudioStreamPlayer2D.new()
		_register_sound_player(player, _sound_2d_players)
		_sound_2d_players.append(player)
	player.stream = sound_stream
	player.bus = _get_bus_name_from_enum(bus)
	player.max_distance = config.default_2d_max_distance \
		if max_distance < 0.0 else max_distance
	player.attenuation = config.default_2d_attenuation \
		if attenuation < 0.0 else attenuation
	player.global_position = position
	_start_sound_player(player, bus)
	return player


## Plays a one-shot sound at a world-space 3D position.
## The returned pooled player is valid for this playback only. Returns null when full.
func play_sound_3d(
	sound_stream: AudioStream,
	position: Vector3,
	bus: AudioEnums.BusName = AudioEnums.BusName.SFX,
	max_distance: float = -1.0,
	unit_size: float = -1.0
) -> AudioStreamPlayer3D:
	if not sound_stream:
		return null
	_ensure_config()
	var player := _find_sound_player(
		_sound_3d_players, bus, config.spatial_3d_pool_limit
	) as AudioStreamPlayer3D
	if not player:
		if _sound_3d_players.size() >= config.spatial_3d_pool_limit:
			return null
		player = AudioStreamPlayer3D.new()
		_register_sound_player(player, _sound_3d_players)
		_sound_3d_players.append(player)
	player.stream = sound_stream
	player.bus = _get_bus_name_from_enum(bus)
	player.max_distance = config.default_3d_max_distance \
		if max_distance < 0.0 else max_distance
	player.unit_size = config.default_3d_unit_size \
		if unit_size < 0.0 else unit_size
	player.global_position = position
	_start_sound_player(player, bus)
	return player


func get_available_sound_player(
	bus: AudioEnums.BusName = AudioEnums.BusName.SFX
) -> AudioStreamPlayer:
	_ensure_config()
	var player := _find_sound_player(_sound_players, bus, config.sound_pool_limit) as AudioStreamPlayer
	if player:
		return player
	if _sound_players.size() >= config.sound_pool_limit:
		return null
	player = _create_sound_player()
	_sound_players.append(player)
	return player


func stop_all_sounds() -> void:
	var request := _begin_music_request()
	for pool in [_sound_players, _sound_2d_players, _sound_3d_players]:
		for player in pool:
			_reset_sound_player(player)
	if _current_music and request == _music_request:
		_stop_music_players()
		current_music_name = ""


func set_bus_volume(bus: AudioEnums.BusName, volume: float) -> void:
	var bus_index := AudioServer.get_bus_index(_get_bus_name_from_enum(bus))
	if bus_index == -1:
		return
	var clamped_volume := clampf(volume, 0.0, 1.0)
	if bus == AudioEnums.BusName.MASTER and _pre_pause_volume >= 0.0:
		_pre_pause_volume = clamped_volume
		_set_bus_volume_raw(bus, config.paused_master_volume)
	else:
		AudioServer.set_bus_volume_db(bus_index, linear_to_db(clamped_volume))
	bus_volume_changed.emit(bus, clamped_volume)


func get_bus_volume(bus: AudioEnums.BusName) -> float:
	if bus == AudioEnums.BusName.MASTER and _pre_pause_volume >= 0.0:
		return _pre_pause_volume
	var bus_index := AudioServer.get_bus_index(_get_bus_name_from_enum(bus))
	if bus_index == -1:
		return 0.0
	return db_to_linear(AudioServer.get_bus_volume_db(bus_index))


## Returns the current public state of one audio bus.
func get_bus_state(bus: AudioEnums.BusName) -> Dictionary:
	var bus_name := _get_bus_name_from_enum(bus)
	var bus_index := AudioServer.get_bus_index(bus_name)
	if bus_index == -1:
		return {}
	return {
		"name": bus_name,
		"volume": get_bus_volume(bus),
		"muted": AudioServer.is_bus_mute(bus_index),
	}


## Returns the current public state of every bus managed by AudioManager.
func get_bus_states() -> Dictionary:
	var bus_states := {}
	for bus in AudioEnums.BusName.values():
		var bus_state := get_bus_state(bus)
		if not bus_state.is_empty():
			bus_states[bus] = bus_state
	return bus_states


func mute_bus(bus: AudioEnums.BusName) -> void:
	_set_bus_mute(bus, true)


func unmute_bus(bus: AudioEnums.BusName) -> void:
	_set_bus_mute(bus, false)


func toggle_bus_mute(bus: AudioEnums.BusName) -> bool:
	var bus_index := AudioServer.get_bus_index(_get_bus_name_from_enum(bus))
	if bus_index == -1:
		return false
	var muted := not AudioServer.is_bus_mute(bus_index)
	AudioServer.set_bus_mute(bus_index, muted)
	return muted


## Optional integration point for a game-specific pause coordinator.
func set_game_paused(paused: bool) -> void:
	if paused:
		if _pre_pause_volume < 0.0:
			_pre_pause_volume = get_bus_volume(AudioEnums.BusName.MASTER)
		_set_bus_volume_raw(
			AudioEnums.BusName.MASTER,
			config.paused_master_volume
		)
	else:
		if _pre_pause_volume >= 0.0:
			var restored_volume := _pre_pause_volume
			_pre_pause_volume = -1.0
			set_bus_volume(AudioEnums.BusName.MASTER, restored_volume)

	for pool in [_sound_players, _sound_2d_players, _sound_3d_players]:
		for player in pool:
			if player.has_stream_playback() and player.bus in [&"SFX", &"Voice"]:
				player.stream_paused = _pre_pause_volume >= 0.0
				if _pre_pause_volume >= 0.0 and not player.stream_paused:
					# Spatial playback can still be waiting for its first physics tick.
					player.stop()
					_pending_sounds[player] = player.play

	for player in _pending_sounds.keys():
		if _pre_pause_volume >= 0.0:
			break
		if _pending_sounds.has(player):
			var resume := _pending_sounds[player]
			_pending_sounds.erase(player)
			if not player.is_queued_for_deletion() and player.stream:
				resume.call()


func get_current_music_name() -> String:
	return current_music_name


func is_music_playing() -> bool:
	return (
		(_current_music != null and _current_music.playing)
		or (_outgoing_music != null and _outgoing_music.playing)
	)


func _create_sound_player() -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.bus = "SFX"
	_register_sound_player(player, _sound_players)
	return player


func _register_sound_player(player: Node, pool: Array) -> void:
	player.process_mode = Node.PROCESS_MODE_ALWAYS
	player.finished.connect(_reset_sound_player.bind(player))
	player.tree_exiting.connect(_remove_sound_player.bind(player, pool), CONNECT_ONE_SHOT)
	add_child(player)


func _remove_sound_player(player: Node, pool: Array) -> void:
	_reset_sound_player(player)
	pool.erase(player)


func _find_sound_player(pool: Array, bus: AudioEnums.BusName, limit: int) -> Node:
	var gameplay_player: Node = null
	for player in pool:
		if player.is_queued_for_deletion():
			continue
		if not _pending_sounds.has(player) and not player.has_stream_playback():
			if player.stream:
				_reset_sound_player(player)
			return player
		if not gameplay_player and player.bus == &"SFX":
			gameplay_player = player

	# UI and voice can interrupt gameplay effects when every voice is in use.
	if pool.size() >= limit and gameplay_player and bus in [
		AudioEnums.BusName.UI, AudioEnums.BusName.VOICE
	]:
		_reset_sound_player(gameplay_player)
		return gameplay_player
	return null


func _reset_sound_player(player: Node) -> void:
	_pending_sounds.erase(player)
	player.stop()
	player.stream = null
	player.volume_db = 0.0
	player.pitch_scale = 1.0


func _start_sound_player(player: Node, bus: AudioEnums.BusName) -> void:
	if _pre_pause_volume >= 0.0 and bus in [AudioEnums.BusName.SFX, AudioEnums.BusName.VOICE]:
		_pending_sounds[player] = _start_sound_player.bind(player, bus)
		return
	player.play()
	_emit_sound_played(player.stream, bus)


func _on_music_finished(player: AudioStreamPlayer) -> void:
	player.stream = null
	if player == _current_music:
		var request := _music_request
		current_music_name = ""
		if request == _music_request:
			music_finished.emit()


func _ensure_config() -> void:
	if not config:
		config = PuppyAudioConfig.new()


func _emit_sound_played(stream: AudioStream, bus: AudioEnums.BusName) -> void:
	sound_played.emit(stream.resource_path.get_file(), _get_sound_type_from_bus(bus))


func _set_bus_mute(bus: AudioEnums.BusName, muted: bool) -> void:
	var bus_index := AudioServer.get_bus_index(_get_bus_name_from_enum(bus))
	if bus_index != -1:
		AudioServer.set_bus_mute(bus_index, muted)


func _set_bus_volume_raw(bus: AudioEnums.BusName, volume: float) -> void:
	var bus_index := AudioServer.get_bus_index(_get_bus_name_from_enum(bus))
	if bus_index != -1:
		AudioServer.set_bus_volume_db(
			bus_index,
			linear_to_db(clampf(volume, 0.0, 1.0))
		)


func _get_bus_name_from_enum(bus: AudioEnums.BusName) -> String:
	match bus:
		AudioEnums.BusName.MASTER: return "Master"
		AudioEnums.BusName.SFX: return "SFX"
		AudioEnums.BusName.MUSIC: return "Music"
		AudioEnums.BusName.VOICE: return "Voice"
		AudioEnums.BusName.UI: return "UI"
		AudioEnums.BusName.AMBIENCE: return "Ambience"
		_: return "Master"


func _get_sound_type_from_bus(bus: AudioEnums.BusName) -> AudioEnums.SoundType:
	match bus:
		AudioEnums.BusName.SFX: return AudioEnums.SoundType.GAMEPLAY
		AudioEnums.BusName.UI: return AudioEnums.SoundType.UI
		AudioEnums.BusName.VOICE: return AudioEnums.SoundType.VOICE
		AudioEnums.BusName.MUSIC: return AudioEnums.SoundType.MUSIC
		AudioEnums.BusName.AMBIENCE: return AudioEnums.SoundType.AMBIENT
		_: return AudioEnums.SoundType.UI
