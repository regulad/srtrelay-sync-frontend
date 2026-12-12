# The interposer

Lines up the SRT streams of several OBS machines running
[ChronoTV](https://github.com/regulad/ChronoTV) by the time each frame
carries, and hands each stream to vMix as an input of its own, so that the
frames vMix takes together were rendered at the same instant.

> This project is intended as a workaround for those that rely on vMix in
> their productions and are not at liberty to use a more extensible piece of
> switching software, like OBS, instead. It works at publishing time against
> vMix 30 and Windows 11 26300.10248, but long-term support is not
> guaranteed.

> Consider [OBS](https://obsproject.com/) with
> [ChronoTV](https://github.com/regulad/ChronoTV) for new productions.

## LLM usage

<!--AI_USAGE_DISCLOSED-->
Anthropic's Claude Code using the model Claude Opus 5.5 was used to accelerate the iteration of this project.

## License

All original work in this repository is licensed under the GNU Affero
General Public License, version 3 or (at your option) any later version; see
[LICENSE.md](./LICENSE.md). [ChronoTV](https://github.com/regulad/ChronoTV),
in `third_party/chronotv`, is under the same license.
