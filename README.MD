<p align="center">
  <img src="Useful Information/Kick.png" width="260">
  <img src="Useful Information/SatansHollow.png" width="260">
  <img src="Useful Information/SolarFox.png" width="260">
  <img src="Useful Information/DominoMan.png" width="260">
  <img src="Useful Information/KozmikKroozr.png" width="260">
  <img src="Useful Information/Tron.png" width="260">
  <img src="Useful Information/Wacko.png" width="260">
  <img src="Useful Information/DiscsOfTron.png" width="260">
  <img src="Useful Information/Journey.png" width="260">
  <img src="Useful Information/Tapper.png" width="260">
  <img src="Useful Information/DemolitionDerby.png" width="260">
  <img src="Useful Information/Timber.png" width="260">
  <img src="Useful Information/TwoTigers.png" width="260">
  <img src="Useful Information/DrawPoker.png" width="260">
</p>

<h1 align="center">Bally Midway MCR FPGA Core</h1>

<p align="center">
  Arcade hardware implementation for MiSTer FPGA
</p>

---

## Overview

FPGA implementation of **Bally Midway's MCR arcade hardware (1981–1985)**: the MCR I, MCR II and MCR III boards with
their Super Sound I/O board (Kick, Solar Fox, Satan's Hollow, Tron, Kozmik Kroozr, Domino Man, Wacko, Journey, Tapper,
Discs of Tron, Timber, Demolition Derby, Two Tigers, Draw Poker). One core runs them all; the `.mra` you launch selects
the game.

This core targets MiSTer FPGA and aims for accurate gameplay behavior, video timing, and sound reproduction.

---

## Core Information

| Field        | Value |
|--------------|--------|
| Core Name    | BallyMidwayMCR |
| Developer    | Bally Midway |
| Players      | 1–2 alternating; Timber / Two Tigers: 2 simultaneous; Demolition Derby: up to 4 simultaneous |

## Games

14 games, plus 20 other versions in `_alternatives`:

| Game | Year | Genre | MAME set | Other versions (`_alternatives`) |
|------|------|-------|----------|----------------------------------|
| Kick | 1981 | Action | `kick` | Kick (Cocktail), Kickman (Upright) |
| Satan's Hollow | 1981 | Shooter | `shollow` | Satan's Hollow (Set 2) |
| Solar Fox | 1981 | Shooter | `solarfox` | Solar Fox (Cabaret) |
| Domino Man | 1982 | Action | `domino` | Domino Man (Set 2) |
| Kozmik Kroozr | 1982 | Shooter | `kroozr` | – |
| Tron | 1982 | Action | `tron` | Tron (5/12), Tron (6/15), Tron (6/17), Tron (6/25), Tron (Germany) |
| Wacko | 1982 | Shooter | `wacko` | – |
| Discs Of Tron (Environmental cabinet, with the Squawk n Talk speech) | 1983 | Shooter | `dotrone` | Discs Of Tron (Upright), Discs Of Tron (Upright, 9/22/83), Discs Of Tron (Environmental, Prototype, 8/9/83) |
| Journey | 1983 | Action | `journey` | – |
| Tapper | 1983 | Action | `tapper` | Tapper (Budweiser, 1/12/84), Tapper (Budweiser, 1/27/84 - Alternate Graphics), Tapper (Budweiser, 12/9/83), Tapper (Root Beer), Tapper (Suntory) |
| Demolition Derby | 1984 | Driving | `demoderb` | Demolition Derby (Cocktail) |
| Timber | 1984 | Action | `timber` | – |
| Two Tigers | 1984 | Shooter | `twotiger` | Two Tigers (Tron Conversion) |
| Draw Poker | 1985 | Casino | `dpoker` | – |

---

## Controls

Default MiSTer gamepad mapping:

| Games | D-Pad / Joystick | A | B | X | Y | Select | Start | Right Shoulder | Left Shoulder |
|-------|------------------|---|---|---|---|--------|-------|----------------|---------------|
| Kick | Spinner: mouse X, left analog stick or D-pad | Button 1 | – | – | – | Coin | Start 1P | Start 2P | Pause |
| Satan's Hollow | Move (2-way) | Button 1 | Button 2 | – | – | Coin | Start 1P | Start 2P | Pause |
| Solar Fox | Move (4-way) | Button 1 | Button 2 | – | – | Coin | – | – | Pause |
| Domino Man, Journey, Tapper | Move (4-way) | Button 1 | – | – | – | Coin | Start 1P | Start 2P | Pause |
| Kozmik Kroozr | Analog stick (move) + spinner (aim): mouse X | Button 1 | Button 2 | – | – | Coin | Start 1P | Start 2P | Pause |
| Tron | 8-way + spinner (aim): mouse X, left analog stick or D-pad | Button 1 | – | – | – | Coin | Start 1P | Start 2P | Pause |
| Wacko | Trackball (move): left stick, D-pad or mouse + right stick (fire, 4-way) | – | – | – | – | Coin | Start 1P | Start 2P | Pause |
| Discs Of Tron | 8-way + spinner (throw): mouse X, left analog stick or D-pad | Button 1 | Button 2 | Aim Down | Aim Up | Coin | Start 1P | Start 2P | Pause |
| Demolition Derby | Steering wheel: mouse X, left analog stick or D-pad | Button 1 | Button 2 | – | – | Coin | Start 1P | Start 2P | Pause |
| Timber | Move (4-way) | Button 1 | Button 2 | – | – | Coin | Start 1P | Start 2P | Pause |
| Two Tigers | Analog stick X (one per player) | Button 1 | Button 2 | Button 3 | Dogfight Start | Coin | Start 1P | Start 2P | Pause |
| Draw Poker | Buttons only | Hold 1 | Hold 2 | Hold 3 | Hold 4 | Coin | Deal | Hold 5 | Pause |

Spinner / wheel games: Game Options has Dial Sensitivity, Dial Direction and "Analog Stick as Dial" (Rate / Wheel).
Draw Poker: Stand and Cancel have no default pad button (map them in the core's button setup).

Operator inputs have their own button slots, unmapped by default (map them in the core's button setup if you want
them on the pad): Service Mode (the test switch; keyboard F2 or 9, held), Service (service credit; 8), Tilt (T), and
Draw Poker's Key In (Q), Key Out (W), Payout (4) and door switches (A / S / D / F).

---

## Features

- Arcade-accurate CPU timing (Z80 main CPU, Super Sound I/O board; Demolition Derby: Turbo Cheap Squeak sound board; Discs of Tron Environmental: Squawk n Talk speech board)
- Tape music: Journey's cassette and Two Tigers' 8-track played from WAV files (see Tape Music)
- Game settings and high scores kept in the game's own NVRAM (Autosave NVRAM, on by default)
- MAME artwork with the `_artwork` MRAs (Demolition Derby, Discs Of Tron, Domino Man, Journey, Kick, Kozmik Kroozr, Satan's Hollow, Solar Fox, Tapper, Timber, Tron, Two Tigers, Wacko)
- Flip Screen option: the whole picture turned 180° in the core (HDMI and analog)
- MiSTer-compatible .mra provided
- Verified ROM definitions with checksums

---

## ROM Requirements

ROM files are **not included**.

To use this arcade core, you must provide legally obtained ROM files.

To simplify setup:

- `.mra` files are provided in the **Releases** section.
- The `.mra` specifies all required ROM files along with checksums.
- The ROM `.zip` filename corresponds to the naming convention used by the MAME project.

For setup instructions and environment configuration, refer to:

MiSTer Arcade ROM guide:  
https://github.com/MiSTer-devel/Main_MiSTer/wiki/Arcade-Roms

---

## Installation

1. Copy the core `.rbf` file to your MiSTer `/_Arcade/cores` folder.
2. Copy the `.mra` files to your MiSTer `/_Arcade` folder, including the `_alternatives` folder (other versions of
   the games).
3. Place the appropriate ROM `.zip` files in your `/games/mame` directory.
4. Launch the core from the MiSTer Arcade menu.

**Artwork (optional):** use the MRAs from the `_artwork` folder instead, and put MAME's artwork `.zip` files in
`/games/mame-artwork/`. The views are chosen under Game Options > Artwork.

---

## Tape Music (Journey, Two Tigers)

Journey played *Separate Ways* from a cassette deck in the cabinet, and Two Tigers had an 8-track. The core plays
these tapes from a WAV file: the MRA loads it when the game starts, and the game switches the tape on and off as the
real machine did (it keeps its place when stopped and loops at the end, like the endless-loop tapes). Without the
file the games run normally, without the music.

**Files** (not included; one WAV per game, in the folder named after the game's MAME set):

```text
games/
├── journey/
│   └── sepways.wav
└── twotiger/
    └── twotiger.wav
```

- **Journey:** `sepways.wav` from MAME's `journey.zip` samples, unzipped.
- **Two Tigers:** must be **one stereo file**. MAME's `twotiger.zip` keeps the 8-track as two mono files
  (`left.wav`, `right.wav`); merge them once with `wav_stereo_merge.py` (in the release's `tools/` folder; Python 3, no extra packages): put it next to MAME's
  `twotiger.zip` and run

  ```bash
  python3 wav_stereo_merge.py twotiger.zip:left.wav twotiger.zip:right.wav twotiger.wav
  ```

**Format:** WAV, 16-bit PCM, mono or stereo, any sample rate (44.1 or 48 kHz typical). Not zipped.

**Your own recording:** any WAV in that format works: save it under the same name. For example, a stereo copy of
*Separate Ways* edited to the arcade tape (the tape is a shortened, faded edit of the album track) makes Journey's
music stereo; the cabinet's deck was stereo too.

**Notes:**

- Needs a MiSTer main binary with MRA file mounting (`<file type="s">` in the MRA; in Main_MiSTer since 2026-10-30).
  On an older one, update Main, or load the WAV by hand from the OSD (**Tape**, shown for these two games).
- Journey switches the tape on in attract mode and for its music section in the game; the service menu has a tape
  test. Two Tigers runs it during play.
- The tape is mixed at MAME's level (a quarter of full scale against the game's sound).

---

## Legal Notice

This project contains **no copyrighted game data**.

Users are responsible for obtaining and using ROM files in accordance with applicable laws.

Do not request ROM files in issues or discussions.

---

## Credits

FPGA core development: RodimusFVC  
Original arcade games © Bally Midway
