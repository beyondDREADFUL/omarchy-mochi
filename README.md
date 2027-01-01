![Mochi, a round white face with a heart, beside smaller faces looking, startled, humming, winking and sleeping](preview.png)

There's a face in your [Omarchy](https://omarchy.org) bar. It watches your pointer, blushes when you pet it, and falls asleep when you leave.

Use T3 Code? [Daifuku](https://github.com/beyondDREADFUL/omarchy-daifuku) is the same face with your coding agents in a ring around it.

![Six animated faces: one watches a moving pointer, one blushes while it is rubbed, one eats a treat, one has a party, one gets dizzy from clicks and one sleeps](images/reactions.gif)

*Drawn much larger than in the bar, where it is 18 pixels wide.*

## Install

You need Omarchy's Quattro shell.

```sh
omarchy plugin add https://github.com/beyondDREADFUL/omarchy-mochi.git --enable
```

Then press **Finish setup** in the notification that pops up. That builds the small program that draws Mochi, on your own computer, in a few seconds. It needs no password.

<details>
<summary>If you say no</summary>

Mochi falls back to OmiWink's way of drawing. That uses more CPU, needs Python 3, and has no hearts, notes or mouth. You can still build it later:

```sh
~/.config/omarchy/plugins/beyond.mochi/native/build.sh
omarchy restart shell
```

</details>

## Play with it

| Do this | And Mochi |
|---|---|
| Move the pointer | looks at it, then loses interest about 3 seconds after you stop |
| Hover | greets you |
| Click | hops, giggles, startles or winks |
| Click five times fast | gets dizzy |
| Rub it | blushes |
| Right-click | eats a treat |
| Middle-click | has a party |
| Scroll on it | is nudged up or down |
| Shake the mouse | is rattled, then cross |
| Race the pointer at it | jumps |
| Play music | sways now and then, not to the beat |
| Leave for a minute | yawns, nods and falls asleep, sooner at night |

Left alone, it looks around, never straight at you, and fidgets its way through 35 idle animations. The nicer you are to it, the fonder it gets of you.

## Settings

Changes apply right away:

```sh
omarchy bar set beyond.mochi personality calm
omarchy bar set beyond.mochi screen DP-5
omarchy bar set beyond.mochi sleepMinutes 10
```

| Setting | Values | Default | |
|---|---|---|---|
| `screen` | monitor model or connector | first screen | Separate several with commas, and the first one connected is used |
| `personality` | `calm`, `normal`, `lively` | `normal` | How often it does something by itself |
| `size` | `small`, `normal`, `large` | `normal` | 16, 18 or 21 pixels |
| `colorful` | `true`, `false` | `true` | Pink hearts and yellow notes, or your theme's own colors if it has any |
| `attentionSeconds` | 1 to 15 | 3 | How long it keeps watching after the pointer stops |
| `sleepMinutes` | 0 to 60 | 1 | 0 means it never sleeps |
| `music` | `true`, `false` | `true` | Sway while music plays |
| `smooth` | `true`, `false` | `true` | `false` moves from pose to pose, which is lighter |

Mochi also follows Omarchy's reduced motion setting.

## Update or remove

Build it again after every update:

```sh
omarchy plugin update beyond.mochi
~/.config/omarchy/plugins/beyond.mochi/native/build.sh
omarchy restart shell
```

To remove it:

```sh
omarchy plugin remove beyond.mochi
```

## What it costs

About a quarter of the CPU of the plugin it grew from while the pointer moves, and none behind a fullscreen window.

Measured on a laptop with an i7-1185G7, Hyprland 0.57 and 60 Hz screens. CPU is in percent of one core.

| | OmiWink 1.2.0 | Mochi |
|---|---|---|
| **CPU while the pointer moves** | **23.8%** | **6.0%** |
| of that, the plugin | 8.5% | 0.5% |
| of that, extra work for Hyprland | 15.3% | 5.5% (±1.3) |
| **Screen updates per second at rest** | **12.5** | **4.6** |
| **Memory of the helper process** | **6.3 MB** | **0.3 MB** |

For scale, a 1080p live wallpaper on the same laptop took about 20% at 30 fps and 33% at 60 fps, also counting Hyprland.

- When nobody has touched the computer for two minutes, it moves less.
- With `smooth` set to `false` it takes about 1% while the pointer moves.

<details>
<summary>How this was measured</summary>

The CPU figures are medians of six interleaved rounds of 2 seconds, compared with the same desktop without a face. Screen updates were counted over 80 seconds, before Mochi looked around while resting, which adds some. The wallpapers were two videos played with mpvpaper, medians of five rounds of 2.5 seconds.

</details>

## How it works

Every screen update costs Hyprland 2 to 4 ms on that laptop, even if a single pixel changed. Qt also redraws its whole window for each frame of an animation. So Mochi is split in two:

- **QML** decides what the face does: `OmiWinkMotion.qml` holds the behavior, `OmiWinkBarWidget.qml` the settings and mouse.
- **A small C program**, `native/omiwink-face`, draws it on a 28 by 28 pixel surface of its own, and only when it has moved enough to see. If it crashes, it is started again.

Nothing is sent over the network and no pointer history is kept. How fond it is of you is stored in `~/.local/state/omarchy/mochi.json`.

<details>
<summary>Running the tests</summary>

```sh
native/test.sh          # the C program, against a made-up compositor
test/motion/run.sh      # the behavior, on a fake clock
test/widget/run.sh      # the bar widget
```

</details>

## Thanks

Mochi is a fork of [OmiWink](https://github.com/anugrahvibi/OmiWink) by Anugrah Vibi, who made the face, its first 25 idle animations and its greetings.

[MIT](LICENSE), as the original.
