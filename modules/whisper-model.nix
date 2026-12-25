# The one Whisper (whisper.cpp ggml) model shared by Stannum (modules/personal-app) and
# Pewter's voice-to-text (modules/pewter, pewter-transcribe). Sylvia 12-25: both must use the
# same model, so a fine-tuned checkpoint later is swapped here, once, for both.
# Store path: world-readable, so neither service needs the other's state dir.
{ fetchurl }:
fetchurl {
  url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin";
  hash = "sha256-xhONbVjsyDIgl+D5h8MvG+i7ChhTKj+I9zTRu/nEHl0=";
}
