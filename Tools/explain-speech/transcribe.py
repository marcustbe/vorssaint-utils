"""Turns an Explain recording into timed words with Whisper large-v3-turbo on the Mac's GPU (MLX).

Run by Vorssaint (`ExplainWhisper.swift`) as: transcribe.py <16 kHz mono 16-bit wav> <model folder> <en|da>, with the
words to expect (names, window titles, Danish words) as a prompt on stdin. Prints {"words": [{start, end, text}]}.
Offline: the model folder is made by setup.sh.
"""
import json
import re
import sys
import wave

import numpy as np

RATE = 16000
FRAME = 480  # 30 ms
LONGEST = 28.0  # Whisper reads 30 s at a time


def load(path):
    with wave.open(path) as file:
        assert (file.getframerate(), file.getnchannels(), file.getsampwidth()) == (RATE, 1, 2)
        return np.frombuffer(file.readframes(file.getnframes()), dtype=np.int16).astype(np.float32) / 32768


def chunks(audio):
    """Speech only, in pieces of at most LONGEST seconds cut at pauses: lists of (start, end)."""
    count = len(audio) // FRAME
    if not count:
        return []
    level = 20 * np.log10(np.sqrt((audio[: count * FRAME].reshape(count, FRAME) ** 2).mean(1)) + 1e-9)
    floor = max(-55.0, np.percentile(level, 95) - 32)
    runs = []
    for index in np.flatnonzero(level > floor):
        if runs and index - runs[-1][1] <= 20:
            runs[-1][1] = index
        else:
            runs.append([index, index])
    pieces, current = [], []
    last = 0.0
    for first, final in runs:
        if final - first < 3:
            continue
        start = max(last, first * FRAME / RATE - 0.25)
        end = min(len(audio) / RATE, (final + 1) * FRAME / RATE + 0.35)
        last = end
        while end - start > 0.05:
            stop = min(end, start + LONGEST)
            if current and sum(b - a for a, b in current) + stop - start > LONGEST:
                pieces.append(current)
                current = []
            current.append((start, stop))
            start = stop
    if current:
        pieces.append(current)
    return pieces


def placed(time, spans):
    """A time in the joined piece, back in the recording."""
    for start, end in spans:
        if time <= end - start:
            return start + time
        time -= end - start
    return spans[-1][1]


def letters(text):
    return " ".join(re.findall(r"\w+", text.lower()))


def spoken(piece, model, usual):
    """The language of a piece: whole Danish sentences in an English recording (or the other way round) would come out
    translated. Single words don't tip it."""
    import mlx.core as mx
    from mlx_whisper.audio import N_FRAMES, N_SAMPLES, log_mel_spectrogram, pad_or_trim
    from mlx_whisper.decoding import detect_language
    from mlx_whisper.transcribe import ModelHolder

    whisper = ModelHolder.get_model(model, mx.float16)
    mel = log_mel_spectrogram(piece, n_mels=whisper.dims.n_mels, padding=N_SAMPLES)
    _, odds = detect_language(whisper, pad_or_trim(mel, N_FRAMES, axis=-2).astype(mx.float16))
    # Norwegian and Swedish are Danish heard wrong.
    danish = sum(odds.get(code, 0) for code in ("da", "no", "nn", "sv"))
    if "-v" in sys.argv:
        print(f"danish {danish:.2f} english {odds.get('en', 0):.2f}", file=sys.stderr)
    if danish > 0.7:
        return "da"
    if odds.get("en", 0) > 0.7:
        return "en"
    return usual


def main():
    import mlx_whisper

    path, model, language = sys.argv[1:4]
    prompt = sys.stdin.read().strip()
    audio = load(path)
    words = []
    for spans in chunks(audio):
        piece = np.concatenate([audio[int(a * RATE) : int(b * RATE)] for a, b in spans])
        result = mlx_whisper.transcribe(piece, path_or_hf_repo=model, language=spoken(piece, model, language), initial_prompt=prompt or None,
                                        condition_on_previous_text=False, word_timestamps=True, temperature=(0.0, 0.4))
        said = letters(result["text"])
        # Near silence Whisper can read its prompt back.
        if len(said.split()) >= 4 and said in letters(prompt):
            continue
        for segment in result["segments"]:
            for word in segment.get("words", []):
                words.append({"start": round(placed(word["start"], spans), 3), "end": round(placed(word["end"], spans), 3),
                              "text": word["word"]})
    json.dump({"words": words}, sys.stdout, ensure_ascii=False)


if __name__ == "__main__":
    main()
