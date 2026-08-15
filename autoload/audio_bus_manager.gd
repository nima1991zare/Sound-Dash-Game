extends Node
## Autoload: AudioBusManager
##
## Creates the "Music" audio bus at startup and attaches an
## AudioEffectSpectrumAnalyzer to it. The spectrum analyzer is used ONLY for
## real-time visual effects (environment pulsing, lights, particles) - never
## for gameplay generation, which comes from the offline analysis so it stays
## deterministic and latency-free.

const MUSIC_BUS := "Music"

## Live instance of the spectrum analyzer effect (query magnitudes from this).
var spectrum: AudioEffectSpectrumAnalyzerInstance = null


func _ready() -> void:
	var idx := AudioServer.get_bus_index(MUSIC_BUS)

	# Create the Music bus if the project has no bus layout containing it.
	if idx == -1:
		idx = AudioServer.bus_count
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, MUSIC_BUS)
		AudioServer.set_bus_send(idx, "Master")

	# Make sure exactly one spectrum analyzer effect exists on the bus.
	var effect_index := -1
	for i in AudioServer.get_bus_effect_count(idx):
		if AudioServer.get_bus_effect(idx, i) is AudioEffectSpectrumAnalyzer:
			effect_index = i
			break

	if effect_index == -1:
		var fx := AudioEffectSpectrumAnalyzer.new()
		fx.buffer_length = 0.05          # short buffer => snappy visuals
		fx.fft_size = AudioEffectSpectrumAnalyzer.FFT_SIZE_1024
		AudioServer.add_bus_effect(idx, fx)
		effect_index = AudioServer.get_bus_effect_count(idx) - 1

	spectrum = AudioServer.get_bus_effect_instance(idx, effect_index) \
			as AudioEffectSpectrumAnalyzerInstance


## Returns the perceptual energy (0..1) of a frequency band right now.
## Converts linear magnitude to dB and maps [-60 dB .. 0 dB] onto [0 .. 1],
## which reacts much more naturally than raw linear magnitude.
func get_band_energy(from_hz: float, to_hz: float) -> float:
	if spectrum == null:
		return 0.0
	var magnitude := spectrum.get_magnitude_for_frequency_range(
			from_hz, to_hz,
			AudioEffectSpectrumAnalyzerInstance.MAGNITUDE_AVERAGE).length()
	var db := linear_to_db(maxf(magnitude, 0.000001))
	return clampf((db + 60.0) / 60.0, 0.0, 1.0)


## Convenience wrappers for the three bands used by the visuals.
func bass_energy() -> float:
	return get_band_energy(20.0, 200.0)


func mid_energy() -> float:
	return get_band_energy(200.0, 2000.0)


func high_energy() -> float:
	return get_band_energy(2000.0, 8000.0)
