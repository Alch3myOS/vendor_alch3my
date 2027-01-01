# getphone: the guide

`getphone` downloads everything a phone needs to be built: its device tree, the shared trees that go
with it, its kernel and its vendor files. It works for any brand, and the repos can be anywhere:
GitHub, GitLab, Codeberg, another site, or a folder on your computer.

**Contents:** [Quick start](#quick-start) · [What you see](#what-you-see) · [Every command](#every-command) ·
[How do I ...](#how-do-i-) · [Add your phone for everyone](#add-your-phone-for-everyone) ·
[Where things are kept](#where-things-are-kept) · [When something goes wrong](#when-something-goes-wrong)

---

## Quick start

You need the ROM's source ([how to get it](https://github.com/Alch3myOS/android#initialize-the-repository))
and Git LFS (`sudo apt install git-lfs`, then `git lfs install`).

```sh
. build/envsetup.sh      # once in every new terminal
getphone tokay           # gets the repos, then offers to lunch
m bacon                  # builds
```

Don't know the codename? Use the name, `getphone pixel 9`, or just `getphone` for a list to pick from.
**Tab** fills in phones and commands.

---

## What you see

**1. Other phones, if the device tree is for more than one.** Enter means only yours.

```
 The device tree of Pixel 9 (tokay) is for these too:
   1) Pixel 9 Pro (caiman)
      also downloads vendor/google/caiman
   2) Pixel 9 Pro XL (komodo)
      also downloads vendor/google/komodo
 Enter = only tokay. 1, 2 or all = those too:
```

**2. The list.** Nothing is downloaded yet. Every repo is there, with where it comes from.

```
 What tokay needs
 1  Device tree
    ↓ device/google/caimito
      from Alch3myOS-Devices, branch 17
 2  Kernel
    ↓ device/google/caimito-kernels
      from codeberg.org/Pyrtle93, branch 17
 ...
 Enter  get 1, 2, 3 and 4, y/n for each
 1-4    get that one from somewhere else
 name   or a link: look there first, for all
 a      add another repo
 q      stop
```

| mark | what it means |
|---|---|
| `↓` | will be downloaded |
| `✔` | here already, and fine |
| `↑` | here, but there's something newer, or it moved. Type `u` to update those |
| `✗` | not found, or left out |

**3. y/n for each repo.** After Enter under the list, it asks for every repo that isn't here yet:

```
 Enter or y adds it, n leaves it out, a adds all the rest
 Add device/google/caimito? [Y/n/a]:
 Add device/google/caimito-kernels? [Y/n/a]:
```

`q` stops, and nothing is changed. What you leave out is asked again the next time. Repos you gave another place
by hand aren't asked: you picked those already. Without the device tree the phone can't be built, and without the
kernel the build stops.

**4. clone-depth.** It remembers your answer, so next time Enter means the same.

| | what you get | good for |
|---|---|---|
| `y` | only the newest commit of each repo: smaller and faster | building |
| `n` | the whole history too | cherry-picks, `git log`, looking after a tree |

If you set up the source with `repo init --depth=1`, it doesn't ask: everything comes without history.

**5. Lunch.** `y` asks for the build type and runs lunch for you. Enter skips it.

---

## Every command

| command | what it does |
|---|---|
| `getphone` | shows every phone and asks which one |
| `getphone tokay` | gets one phone. Run it again any time: it only gets what's missing |
| `getphone tokay caiman` | gets several |
| `getphone check` | is everything here, whole and the newest? Downloads nothing |
| `getphone update` | gets what's new for your phones and lists what changed |
| `getphone remove caiman` | takes a phone out and frees the space |
| `getphone houji TheirName` | looks in that GitHub account first |
| `getphone houji LINK` | the same with a link to any site, or a folder |
| `getphone tokay -y` | asks nothing, for scripts |
| `getphone help` | the short version of this |

`check` and `update` take a phone too: `getphone check tokay`. Without one, it's every phone you have.

---

## How do I ...

### ... only build when everything is here?

```sh
getphone check tokay && brunch tokay
```

It also names repos that are on your source's list but not on your disk, like another phone's vendor files, and
damaged ones. Those don't stop the build: it leaves them out.

### ... get a phone that isn't on the list?

`getphone houji`. If its repos aren't in [Alch3myOS-Devices](https://github.com/orgs/Alch3myOS-Devices/repositories),
it asks where they are. Type the GitHub name of who has them, or paste a link. It finds the kernel, the
vendor files and the shared trees by itself, in that account first.

### ... get one repo from somewhere else?

Type its number in the list and pick one of the places, or "Somewhere else". You can also paste the link
right at the `>`. A branch goes after it:

```
 > https://github.com/MyName/device_google_caimito my-branch
```

It works for repos you have already, too: getphone swaps them, unless there's work of your own in there.

### ... use my own fork every time?

Write it in `.repo/getphone.conf`. That's only for you:

```
from MyName
device/google/caimito https://github.com/MyName/device_google_caimito my-branch
```

`from` is an account to look in first, for everything. A line with a folder is for that one repo, and counts
when that repo isn't here yet.

### ... add a repo that isn't on the list, like hardware/xiaomi?

Type `a` in the list, then its folder, then where it comes from.

### ... change my mind about clone-depth?

For the next downloads: just answer differently. To get the history of a repo you have already, take
`clone-depth="1"` out of its line in `.repo/local_manifests/alch3my_phones.xml`, then sync it:

```sh
repo sync -c device/google/caimito
```

### ... keep my own changes safe?

You don't have to do anything. `getphone` never touches a repo with changed files, commits that aren't online
or stashes. It says which one it left alone and why. `getphone remove` deletes nothing at all in that case.

### ... take a phone out again?

`getphone remove caiman`. It shows what goes and how much space that frees, then asks. What another phone
still uses stays.

---

## Add your phone for everyone

For maintainers. Two things, once:

**1. Name your repos after their folders**, with a `17` branch:

| folder | repo |
|---|---|
| `device/xiaomi/houji` | `device_xiaomi_houji` |
| `device/xiaomi/sm8650-common` | `device_xiaomi_sm8650-common` |
| `kernel/xiaomi/sm8650` | `kernel_xiaomi_sm8650` |
| `vendor/xiaomi/houji` | `vendor_xiaomi_houji` |

The device tree needs an `alch3my_houji.mk`: that's how getphone knows it's for this ROM.

It reads the rest from the tree itself: the makefiles it includes, the kernel it names, and its
`.dependencies` file. Use that file for a repo with another name or branch:

```json
[
  {
    "repository": "TheirName/kernel_sm8650",
    "target_path": "kernel/xiaomi/sm8650",
    "branch": "hyper"
  }
]
```

**2. Put your account in the shared list**, [`vendor/alch3my/build/phone-repos.txt`](phone-repos.txt).
Skip this if your repos are in Alch3myOS-Devices.

```
houji                 TheirName        # Xiaomi 14
vendor/xiaomi/houji   https://gitlab.com/SomeoneElse/vendor_xiaomi_houji
```

- A line with a **codename** says whose account has that phone's repos. The name after the `#` is what people
  can type: `getphone xiaomi 14`.
- A line with a **folder** is for one repo that's somewhere else. Add the branch when it isn't `17`.
- You don't have to write them yourself: get your phone once with `getphone houji`, and at the end it prints
  the lines to add.

Commit it and push, or send it to the team. After their next `repo sync` it works for everybody.

**When a repo moves**, change its line. `getphone check` then says it moved, and `getphone update` gets it from
the new place. The old copy stays until the new one is here.

---

## Where things are kept

| file | what's in it | who it's for |
|---|---|---|
| `vendor/alch3my/build/phone-repos.txt` | the shared list | everyone |
| `.repo/local_manifests/alch3my_phones.xml` | what getphone downloaded. `repo sync` reads it, so a normal sync updates your phones too | you |
| `.repo/getphone.conf` | your own places, and the answers it remembers | you |
| `.repo/getphone-old` | what was damaged and moved out of the way. Delete it when you don't need it | you |

When a repo can come from several places, the first one of these wins: what you typed, `.repo/getphone.conf`,
the shared list, Alch3myOS-Devices, LineageOS (and TheMuppets for vendor files).

---

## When something goes wrong

Running the same command again is always safe: it goes on where it stopped.

| it says | what to do |
|---|---|
| `getphone: command not found` | `. build/envsetup.sh` in this terminal |
| `This terminal still has the old getphone` | the same: `. build/envsetup.sh` |
| `Git LFS isn't installed` | `sudo apt install git-lfs`, then `git lfs install` |
| `no device tree for houji` | type who has it: a GitHub name or a link. Is there an `alch3my_houji.mk` in the tree? |
| `left out: not found online` | type its number and give it a link. If the build doesn't miss it, leave it |
| `online there's only ... (made for an older Android version)` | nobody has brought it to Android 17 yet. Its number gets it from somewhere else |
| `it has no kernel in it` | that repo only has lists, not the kernel. Its number gets another one |
| `isn't whole: 3 of its big files are missing` | `getphone tokay` gets the rest. If it keeps saying so, that site doesn't have the files, or wants you to log in |
| `It stays, because it has 2 changed files` | that's your work. Commit and push it, or undo it, then `getphone update` |
| `is on your source's list, but it isn't here` | a download that was cut off, or a folder that was deleted. It says how to get it, and how to take it off the list |
| `is damaged: git can't read it` | `getphone houji` gets it again. Files of yours stay, in the repo or in `.repo/getphone-old` |
| `GitCommandError` or `GitPopenCommandError` in a build, with the name of a repo | that repo isn't here or is damaged, and `vendor/alch3my` is an older one. Sync it, or get the repo again with `getphone houji` |
| `was left out, and tokay can't be built without it` | you said n to the device tree. `getphone tokay` asks again |
| `was damaged, so it's in .repo/getphone-old now` | nothing: it downloads it again. Delete that folder when you like |
| `can't look online` | the internet or that site is down. Try again later |
| `could not read Username for 'https://github.com'` | the repo is private or doesn't exist. For a private one: `gh auth login` |
| `only 12 GB free here` | make room, or take a phone out with `getphone remove` |
| `Line 4 of ... phone-repos.txt is left out` | only that line has a mistake, and it says which one. The rest works |

Still stuck? Ask in [Alch3myOS Discussion](https://t.me/Alch3myDiscussion), and paste everything getphone printed.
