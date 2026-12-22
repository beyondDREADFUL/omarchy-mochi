![Mochi, a round white face with a heart, beside smaller faces looking, startled, humming, winking and sleeping](preview.png)

Mochi lives in your [Omarchy](https://omarchy.org) bar and watches your pointer. Stop moving and it loses interest after about three seconds. Leave the computer and it falls asleep.

It is a fork of [OmiWink](https://github.com/anugrahvibi/OmiWink) by Anugrah Vibi, who made the face, its 25 first idle animations and its greetings.

## Install

```sh
omarchy plugin add https://github.com/beyondDREADFUL/omarchy-mochi.git --enable
~/.config/omarchy/plugins/beyond.mochi/native/build.sh
omarchy restart shell
```

The second line builds the small C program that draws the face. It needs `gcc`, `wayland` and `wayland-protocols`. Run it again after an update. Without it Mochi still works, but falls back to the original way of drawing, which uses more CPU, needs Python 3 and has no hearts, notes or mouth.

## What it reacts to

| You | Mochi |
|---|---|
| Move the pointer | Looks at where it is |
| Hover | Greets you |
| Click | Hops, giggles, blinks or winks |
| Click five times fast | Gets dizzy |
| Rub it | Blushes |
| Right-click | Eats a treat |
| Middle-click | Has a party |
| Scroll on it | Gets nudged up or down |
| Shake the mouse | Is rattled, then cross |
| Race the pointer at it | Jumps |
| Play music | Sways now and then (not to the beat) |
| Leave for five minutes | Falls asleep, sooner at night |

In between it plays 35 idle animations. It grows a little fonder of you when you are nice to it.

## Settings

```sh
omarchy bar set beyond.mochi personality calm
```

| Key | Values | Default |
|---|---|---|
| `screen` | Monitor model or connector, comma separated | first screen |
| `personality` | `calm`, `normal`, `lively` | `normal` |
| `size` | `small`, `normal`, `large` | `normal` |
| `colorful` | `true`, `false` | `true` |
| `attentionSeconds` | 1 to 15 | 3 |
| `sleepMinutes` | 0 to 60, 0 is never | 5 |
| `music` | `true`, `false` | `true` |
| `smooth` | `true`, `false` | `false` |

It follows Omarchy's reduced motion setting.

## How it works

A Qt Quick animation redraws its whole window for every frame, however small it is. So QML only decides what the face does, and `native/omiwink-face` draws it on a 28 by 28 surface of its own. If that crashes it is started again.

Most of the cost is not in the plugin, though. Every update of the screen, even of a single pixel, takes Hyprland 2 to 4 ms. So the face moves like a sprite: from pose to pose, with a drawing in between for the large moves, and nothing for changes too small to see. Set `smooth` to `true` to have every movement drawn in full.

Measured on one laptop (i7-1185G7, Hyprland 0.57, 60 Hz), in percent of one CPU core:

| | OmiWink 1.2.0 | Mochi |
|---|---|---|
| Pointer moving: plugin | 8.2% | 0.3% |
| Pointer moving: added to Hyprland | 15.6% | 0.7% (±0.9) |
| At rest: screen updates per second | 12.0 | 0.65 |
| Memory of the helper process | 6.3 MB | 0.3 MB |

The first two are medians of seven interleaved rounds of 2.2 seconds against the same desktop without a face, the updates were counted over 150 seconds. A reaction such as the party moves more: it adds about 3% to Hyprland for the three seconds it lasts.

Nothing is sent over the network and no pointer history is kept. How fond it is of you is stored in `~/.local/state/omarchy/mochi.json`.

## Tests

```sh
native/test.sh
test/motion/run.sh
test/widget/run.sh
```

## License

[MIT](LICENSE), as the original.
