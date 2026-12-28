const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/** Ramps the output volume, then returns it to the level the user had. */
export class Fader {
  #saved = null
  constructor(audio) { this.audio = audio }

  async out() {
    if (this.#saved) return
    this.#saved = await this.audio.getVolume()
    await this.#ramp(this.#saved, 1, 0, 250)
  }

  async in() {
    const saved = this.#saved
    if (!saved) return
    this.#saved = null
    await this.#ramp(saved, 0, 1, 1000)
  }

  async #ramp(volume, from, to, ms) {
    const started = Date.now()
    for (let progress = 0; progress < 1;) {
      await sleep(25)
      progress = Math.min(1, (Date.now() - started) / ms)
      await this.audio.setVolume(volume, from + (to - from) * progress)
    }
  }
}
