/** Decides what happens to phone calls. Phone means the phone's music and calls; computer means computer audio only. */
export class CallFlow {
  source = 'computer'
  isRinging = false
  isAudioHere = false
  isActive = false
  #isLinked = false
  #staysOnPhone = false
  #wasHere = false

  select(source) {
    if (source === this.source) return []
    this.source = source
    if (source === 'phone') return ['connect']
    this.#reset()
    // Closing the link leaves an ongoing call on the phone.
    return ['hidePrompt', 'disconnect']
  }

  ringing(ringing) {
    if (this.source !== 'phone' || ringing === this.isRinging) return []
    this.isRinging = ringing
    if (ringing) this.#staysOnPhone = false
    return ringing ? ['showPrompt', 'prepare'] : ['hidePrompt']
  }

  active(active) {
    if (active === this.isActive) return []
    this.isActive = active
    if (active) return this.moveHereIfNeeded()
    const wasHere = this.#wasHere
    this.#staysOnPhone = this.#wasHere = false
    // Android resumes music by itself after a call.
    return wasHere ? ['keepMusicPaused'] : []
  }

  /** The link can come up in the middle of a call. */
  linked() {
    this.#isLinked = true
    return this.moveHereIfNeeded()
  }

  linkLost() {
    this.#reset()
    return ['hidePrompt']
  }

  audio(isHere) {
    if (isHere === this.isAudioHere) return []
    this.isAudioHere = isHere
    if (isHere) this.#wasHere = true
    return isHere ? ['showInCall', 'pausePhoneMusic'] : ['hidePrompt']
  }

  /** The user chose the phone for this call, so it is not pulled back. */
  leaveOnPhone() { this.#staysOnPhone = true }

  takeHere() {
    this.#staysOnPhone = false
    return this.moveHereIfNeeded()
  }

  moveHereIfNeeded() {
    const wanted = this.source === 'phone' && this.#isLinked && this.isActive
    return wanted && !this.isAudioHere && !this.#staysOnPhone ? ['moveHere'] : []
  }

  #reset() {
    this.isRinging = this.isAudioHere = this.isActive = false
    this.#isLinked = this.#staysOnPhone = this.#wasHere = false
  }
}
