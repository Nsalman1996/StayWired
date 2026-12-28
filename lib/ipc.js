import { connect } from 'node:net'
import { paths } from './paths.js'

/** Sends one command to the running service. Rejects when it is not running. */
export function send(command) {
  return new Promise((resolve, reject) => {
    const connection = connect(paths().socket)
    let data = ''
    connection.setEncoding('utf8')
    connection.on('connect', () => connection.write(`${command}\n`))
    connection.on('data', (chunk) => { data += chunk })
    connection.on('error', reject)
    connection.on('end', () => {
      try {
        const reply = JSON.parse(data)
        if (reply.error) reject(new Error(reply.error))
        else resolve(reply)
      } catch (error) { reject(error) }
    })
  })
}
