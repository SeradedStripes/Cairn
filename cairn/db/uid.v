module db

import crypto.rand
import encoding.base32

const uid_alphabet = '0123456789abcdefghjkmnpqrstvwxyz'
const uid_length = 26

// new_uid returns a 26 character Crockford base32 identifier with 128 bits of randomness.
pub fn new_uid() !string {
	bytes := rand.bytes(16)!
	encoding := base32.new_encoding_with_padding(uid_alphabet.bytes(), base32.no_padding)
	uid := encoding.encode_to_string(bytes)
	if uid.len != uid_length {
		return error('generated uid has length ${uid.len}, expected ${uid_length}')
	}
	return uid
}
