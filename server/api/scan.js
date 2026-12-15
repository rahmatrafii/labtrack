import { receiveScan } from '../lib/receive.js'
import { storeScan } from '../lib/storage.js'

export default {
  fetch(request) {
    return receiveScan(request, process.env.SCAN_TOKEN, storeScan)
  }
}
