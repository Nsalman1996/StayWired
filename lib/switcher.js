export class PhoneNotConnected extends Error {
  constructor() { super('Phone not connected') }
}

/** Owns which source is audible. The old source is always silent before the new one is let through. */
export class Switcher {
  current = 'computer'
  switching = false

  constructor({ silence, pause, fadeOut, fadeIn, isPhoneReady }) {
    Object.assign(this, { silence, pause, fadeOut, fadeIn, isPhoneReady })
  }

  get other() { return this.current === 'phone' ? 'computer' : 'phone' }

  async select(target) {
    if (target === this.current || this.switching) return
    if (target === 'phone' && !this.isPhoneReady()) throw new PhoneNotConnected()
    this.switching = true
    const old = this.current
    try {
      await this.fadeOut()
      try {
        await this.silence(old)
        this.current = target
      } catch (error) {
        await this.silence(target).catch(() => {})
        throw error
      }
      await this.pause(old).catch((error) => console.error(`pause: ${error.message}`))
    } finally {
      await this.fadeIn().catch((error) => console.error(`fade: ${error.message}`))
      this.switching = false
    }
  }
}
