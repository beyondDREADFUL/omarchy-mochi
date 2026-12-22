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

It follows Omarchy's reduced motion setting.

## How it works

A Qt Quick animation redraws its whole window for every frame, however small it is. So QML only decides what the face does, and `native/omiwink-face` draws it on a 28 by 28 surface of its own. It reads the pointer's position from Hyprland's local socket, less often when little is happening, and draws only when something has visibly moved. If it crashes it is started again.

On one laptop, following a moving pointer took 0.14% of a CPU core against 4.19% for OmiWink 1.2.0, and 0.10% against 1.02% with the pointer still. That is the plugin's own use, from runs of 12 and 30 seconds. It leaves out what Hyprland spends on showing the frames.

Nothing is sent over the network and no pointer history is kept. How fond it is of you is stored in `~/.local/state/omarchy/mochi.json`.

## Tests

```sh
native/test.sh
test/motion/run.sh
test/widget/run.sh
```

## License

[MIT](LICENSE), as the original.
