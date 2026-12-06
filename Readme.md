# Super Cario Engine

**EL2003 – Computer Organization and Assembly Language (BCS Fall 2026)**
National University of Computer & Emerging Sciences, Chiniot-Faisalabad Campus

A 16-bit side-scrolling platform game written entirely in x86 assembly (NASM) for DOSBox.
It is our version of the *Super Mario Engine* project, themed as a car: Mario is **Cario**, Goombas are
traffic **cones**, Koopas are **tyres**, mushrooms are **fuel cans** and coins are **gears**.
All artwork (sprites, tiles, font, screens) is original and drawn as ASCII-art bitmaps in the source.

---

## Team

| Name | Roll number | Modules built |
|---|---|---|
| Nisha Abbas | 25F-0775 | 1, 2, 3, 4, 5, 6, 7 |
| Fatima Ahmad | 25F-0721 | 8, 9, 10, 11, 12, 13, 14, 15 |

- Section: CS 3rd Semester, Section F
- Lab instructor: Mr. Shahzad Tanveer
- Repository: https://github.com/nishazubair/super_cario_engine

| Modules | Topic |
|---|---|
| 1 | Program skeleton and build setup |
| 2 | Video mode and colours |
| 3 | Level map and tile drawing |
| 4 | Sprites |
| 5 | Frame buffer and block operations |
| 6 | Camera and scrolling |
| 7 | Keyboard interrupt handler |
| 8 | Timer and game clock |
| 9 | Player movement and physics |
| 10 | Collision detection |
| 11 | Enemies and shells |
| 12 | Blocks, coins and power-ups |
| 13 | Score, health, lives and HUD |
| 14 | Game states, screens and menus |
| 15 | Win, lose, restart and clean exit |

---

## Repository contents

| File | Description |
|---|---|
| `cario.asm` | Complete source code (single file, heavily commented) |
| `MARIO.COM` | The assembled game |
| `README.md` | This file |
| Project report (.docx) | Report with screenshots, rules verification and contributions |

---

## Build and run

**Requirements:** [NASM](https://www.nasm.us) and [DOSBox](https://www.dosbox.com) 0.74-3 or later.

**Build** (from the project folder):

```
nasm -f bin cario.asm -o MARIO.COM
```

**Run in DOSBox:**

```
mount c C:\path\to\project\folder
c:
MARIO.COM
```

Set `cycles=max` in the DOSBox configuration (or in the `[cpu]` section of the config file) for smooth
speed. The game runs in VGA mode 13h (320 x 200, 256 colours) at 30 frames per second.

---

## Controls

| Key | Action |
|---|---|
| Left / Right arrow | Move left / right |
| Left Shift | Run (hold while moving) |
| Space | Jump (only on the ground; hold for a higher jump) |
| Up / Down arrow | Move the menu highlight |
| Enter | Select in menus, continue on end screens |
| P | Pause / resume |
| Esc | Back to the title (from the title: exit to DOS) |

### Debug keys (listed here as required)

| Key | Effect |
|---|---|
| T | Sets the clock to 5 seconds (to test the time-out death) |
| C | Sets the coins counter to 99 (collect one more for a 1-UP) |

---

## How to play

Drive Cario across a level 240 tiles wide (3,840 pixels). Collect gears, break bricks as Super Cario,
grab fuel cans, stomp cones and tyres, and touch the flag pole at the end before the 300-second
clock runs out. You start with 3 lives as Small Cario (health 1).

- **Score:** coin +200, stomp chain 100 / 200 / 400 / 500 / 800 / 1000 / 2000 / 4000 / 5000 / 8000 then 1-UP,
  kick a shell +400, shell kill +500 each, fuel can +1000, brick +50 (Super only),
  flag pole 100 to 5000 by height, time left x 50 at the end.
- **Health:** an enemy touch turns Super into Small (about 2 s of blinking invulnerability) and kills Small Cario.
- **Instant life loss:** falling into a pit or the clock reaching 0.
- **Extra life:** every 100 coins. Lives never exceed 99 and the score is capped at 999,999.

---

## Game states

The game is driven by one state variable and a jump table (`state_table`). Every tick the main loop
waits for the timer, calls the procedure of the current state, then copies the frame buffer to the screen.

| State | What happens |
|---|---|
| TITLE | Live level start with the START / EXIT menu. Up/Down move the highlight; Enter on START begins a new game; Enter on EXIT or Esc leaves the program. |
| PLAYING | One frame per tick in the manual's order: keys, hero, enemies, collisions and items, clock, death and flag checks, camera, drawing. P pauses, Esc returns to the title. |
| PAUSED | Picture, updates and clock frozen, "PAUSED" panel shown. P resumes, Esc goes to the title. |
| DYING | Enemies, clock and keys frozen. Cario hops up about 48 pixels (no hop for a pit) and falls off the screen. |
| LIFE LOST | Shows the lives left for about 2 seconds, then the level is reset and play resumes. If no lives are left, goes to GAME OVER instead. |
| WIN SEQUENCE | Flag points are added, Cario slides down the pole, then a short pause. |
| LEVEL COMPLETE | Shows score, coins and time left; time x 50 is added to the score. Enter returns to the title. |
| GAME OVER | Shows the final score. Enter returns to the title. |
| EXIT | Restores the timer rate, both interrupt vectors and text mode, then returns to DOS. |

Every quit request only sets the state to EXIT, so there is a **single exit path** and the vectors are always restored.

---

## Memory choices

- The game is one `.COM` program (`ORG 100h`): code, data and stack share one 64 KB segment.
  The data section holds the 128-byte key table, sprite and tile bitmaps (ASCII art decoded at start-up),
  the font, the original level map (240 x 12 = 2,880 bytes), the working map (a second 2,880 bytes)
  and the enemy table (8 records of 20 bytes).
- **Frame buffer:** 64,000 bytes cannot sit beside the code, so it lives in the free 64 KB segment
  immediately after the program, at `CS + 1000h` (stored in `bufseg`). DOS gives a `.COM` program all
  free conventional memory at start-up, so no allocation call is needed.
- **Two map copies:** the original is never changed; the working copy changes when blocks are hit and
  coins are taken. `ResetLevel` copies the original back with one `REP MOVSW`.
- **Frame buffer operations:** cleared with `REP STOSW`, copied to `A000h` with one `REP MOVSW` per tick.
- **Fixed point:** positions and velocities use 8.8 format. A position is a whole-pixel word with its
  fraction byte stored 8 bytes later in the same record, so `AddFixed(ptr, vel)` updates any record.
- **Calling convention:** inputs go on the stack (callee removes them with `RET n`); every procedure
  preserves all registers it does not return.

---

## Level contents

| Element | In our level |
|---|---|
| Size | 240 x 12 tiles |
| Pits | 3 (3, 3 and 2 tiles wide; columns 50, 110, 170) |
| Pipes | 3 (heights 2, 3, 3; columns 36, 76, 130) |
| "?" blocks | 3 with a coin (columns 12, 23, 94), 2 with a mushroom (columns 21, 92) |
| Brick groups | 2 groups of 3 (columns 20–24 and 90–94, row 6) |
| Free coins | 18 (3 above pits) |
| Enemies | 4 cones (Goombas) and 2 tyres (Koopas) |
| End of level | Four ascending stairs (columns 207–210), 7-tile flag pole (column 216) with a base block |

---

## Deviations from the manual

- **Theme:** the game is themed as a car (Cario, cones, tyres, fuel cans, gears). Rules are unchanged.
- **Level size:** 240 tiles instead of the minimum 60, so the last camera position is 3,520 (not 640).
- **Tuned physics constants:** we run at 30 frames per second and tuned the Appendix A.5 values so the game
  feels faster: acceleration, friction, walk, run, max fall speed, jump cut-off, bounce and shell speed are
  2x the suggested values, and gravity is 4x (it scales with the square of the speed factor). The jump
  start speed was adjusted so the jump is still about 3.8 tiles. All Section 5.2 checks (3-tile pipe,
  3-tile pit, four stairs, hitting a "?" block from the ground) still pass.
- **Debug keys:** T and C, listed above, as allowed by the manual.

## Bonus features

None attempted.

## Known limitations

- The BIOS clock runs about 1.65 times fast while the game is running, because the original timer
  handler is chained 30 times a second instead of 18.2. Fix: call it only on every second or third tick.
- Holding Space makes Cario jump again as soon as he lands. Fix: require the key to be released between jumps.
- One level only, no sound and no walking animation.
- A coin block gives only the score and the counter; there is no coin pop-up graphic.
- Tested in DOSBox only. On real hardware, some keyboards send extra `E0h 2Ah` codes with the arrow keys
  that the handler would read as Shift. Fix: filter the full `E0h` sequences.
