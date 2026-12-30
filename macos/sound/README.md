# sound

10-полосный эквалайзер, декодирование локальных файлов через CoreAudio / ExtAudioFile и вывод звука на macOS. Формат сэмплов — interleaved stereo `f32`, 44 100 Гц.

- **`eq/`** — чистый 10-полосный эквалайзер с преампа, пресетами и лимитером.
- **`files/`** — чтение аудиофайлов через macOS (`File`: MP3, AAC, M4A, ALAC, FLAC, WAV, AIFF) и тегов/обложек/текстов (`read_tags`, `read_folder`, включая `.ogg`).
- **`speaker/`** — вывод через CoreAudio (`Speaker`: `write`, `pause`, `resume`, `flush`, `finish`, `volume`, `heard`, `state`).
- **`mac/`** — C-реализация `sound.Mac` (`files.c`, `speaker.c`, `devices.c`).
