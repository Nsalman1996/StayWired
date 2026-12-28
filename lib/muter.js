/**
 * Keeps every stream of the silenced source muted, including ones that start later.
 * Sound servers remember mutes per app, so apps muted here are recorded and unmuted when they
 * next appear. Streams the user muted are never touched.
 */
export class StreamMuter {
  #queue = Promise.resolve()
  #silenced = 'phone'

  constructor(audio, isPhone, ours = new Set(), save = () => {}) {
    Object.assign(this, { audio, isPhone, ours, save })
  }

  silence(source) {
    this.#silenced = source
    return this.refresh()
  }

  refresh() { return this.#enqueue((stream) => (this.#silenced === 'phone') === this.isPhone(stream)) }

  release() { return this.#enqueue(() => false) }

  #enqueue(shouldMute) {
    const run = this.#queue.then(() => this.#apply(shouldMute))
    this.#queue = run.catch(() => {})
    return run
  }

  async #apply(shouldMute) {
    const streams = await this.audio.listStreams()
    const mute = streams.filter((s) => shouldMute(s) && !s.muted)
    const unmute = streams.filter((s) => !shouldMute(s) && s.muted && this.ours.has(s.app))
    if (!mute.length && !unmute.length) return
    for (const s of mute) this.ours.add(s.app)
    this.save(this.ours)
    for (const s of mute) await this.audio.setMuted(s.id, true)
    for (const s of unmute) await this.audio.setMuted(s.id, false)
    for (const s of unmute) if (!mute.some((m) => m.app === s.app)) this.ours.delete(s.app)
    this.save(this.ours)
  }
}
