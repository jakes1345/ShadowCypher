# ShadowOS releases

What ShadowOS systems are updated from. A release is every package a system is made of, some 750, at one version each: Arch's, and ShadowOS's own on top. It is built into an image, started, installed, and an older installation is updated to it, before anybody gets it. Nothing Arch does reaches those packages in between.

`shadow-update` installs the newest release. `shadow-update --undo` goes back to the one before it, and `shadow-update --redo` takes the newer one after all.

## Where it comes from

`https://shadowcypher.site/os/stable/x86_64` is the newest release, and `https://shadowcypher.site/os/<release>/x86_64` is one by name, such as `2026.12.30`. Each holds four pacman repositories:

| Repository | What is in it |
|---|---|
| `[shadowos-system]` | Every package of the release |
| `[core]` `[extra]` `[multilib]` | Arch's lists as they were when the release was made, for the programs people add themselves. The packages come from Arch's mirrors, and from the Arch Linux Archive once a mirror has moved on, so what you add fits the system you have |

The lists are signed with ShadowOS's key, the one in `shadowos-keyring`. Arch's packages keep the signature of the Arch packager who made them, and ours have ours. pacman checks both, and takes no list without a signature.

Behind the address are the assets of GitHub releases, and `www/_redirects` says which file is where. A release stays for 30 days, and the newest five stay whatever their age.

The sources of Arch's packages are Arch's: `https://gitlab.archlinux.org/archlinux/packaging/packages/<name>`, at the tag of the version. Those of ShadowOS's own are in this repository.

## When there is a new one

The `release-os` workflow looks every four hours. A release is made

- a day after the last, when any package has a new version;
- at once, when it is one of those named in `urgent`;
- after three days in any case.

If a test fails, nothing is published, and everybody stays on the release they have. To make one now, run the workflow by hand.

## A version of our own of any package

Put its recipe in `packaging/arch/`, as for every other package there. On equal names ours is taken. If Arch has had a newer version for half a day and ours has not followed, the release has Arch's until it does (`behind.sh`).

The kernel is such a package. It takes too long to build with the others, so `packaging/arch/build-kernel.sh` does it, when Arch has a new version of `linux-hardened` or its recipe has changed.

## The scripts

| Script | What it does |
|---|---|
| `look.sh` | Says whether a release is due, and what it is called |
| `assemble.sh` | Puts one together, and checks that it needs nothing from anywhere else |
| `publish.sh` | Signs the lists, sends what is new, makes it the newest, and clears away old releases |
| `fetch.sh` | Gets a published release back, for the tests |

`shadowos/build.sh` calls `assemble.sh`, so an image you build is made the same way. To look at a release without publishing it, on Arch:

```bash
sudo packaging/release/assemble.sh https://shadowcypher.site/arch/shadowos/x86_64 2026.12.30 /tmp/release
```

To serve releases yourself, have `publish.sh` write to a directory instead of to GitHub, sign with a key of your own, and change the address in `/etc/pacman.d/shadowos-system` and `/etc/pacman.d/shadowos-arch`:

```bash
SIGN_KEY=<fingerprint> packaging/release/publish.sh /tmp/release /srv/shadowos
```

`shadowos/tests/release-test.sh` runs all of this on small releases of its own: moving a system over from Arch, updating, undo and redo, a list or package somebody changed, and an old release offered as a new one.
