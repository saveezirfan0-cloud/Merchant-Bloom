/**
 * Shared narration settings for the tutorial and walkthrough videos.
 * PIPER_ARGS: steadier, slightly slower delivery than Piper's defaults.
 * VOICE_FX: trim rumble, add a little warmth and presence, tame sibilance, gentle compression,
 * broadcast loudness (-16 LUFS, -1.5 dBTP) and a limiter. Apply once, at the final encode.
 */
export const PIPER_ARGS = ["--sentence-silence", "0.45", "--length-scale", "1.08", "--noise-scale", "0.55", "--noise-w-scale", "0.7"];
export const VOICE_FX = ["highpass=f=75", "equalizer=f=200:t=q:w=1:g=1.5", "equalizer=f=3200:t=q:w=1.4:g=2",
  "deesser=i=0.4", "acompressor=threshold=-22dB:ratio=2.5:attack=8:release=150:makeup=2",
  "loudnorm=I=-16:TP=-1.5:LRA=7", "alimiter=limit=0.89:level=false", "aresample=48000"].join(",");
/** Final audio encode: 48 kHz stereo AAC. */
export const AUDIO_OUT = ["-c:a", "aac", "-b:a", "160k", "-ar", "48000", "-ac", "2"];
