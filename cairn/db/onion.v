module db

import crypto.ed25519
import crypto.sha3
import crypto.sha512
import encoding.base32
import encoding.base64
import x.json2

// OnionIdentity is a service's persistent Tor v3 onion identity.
// The private key is stored in Tor's ED25519-V3 file format.
// The hostname is derived from the public key half of that key.
pub struct OnionIdentity {
pub:
	service_uid string
	private_key string
	hostname    string
}

// onion_hostname derives the v3 onion hostname for a stored private key.
pub fn onion_hostname(private_key string) !string {
	pubkey := onion_public_key(private_key)!
	return onion_hostname_for_public_key(pubkey)
}

// onion_public_key extracts the public key half of a stored private key.
pub fn onion_public_key(private_key string) ![]u8 {
	secret := decoded_onion_secret(private_key)!
	mut pubkey := []u8{len: ed25519.public_key_size}
	copy(mut pubkey, secret[ed25519.seed_size..])
	return pubkey
}

// decoded_onion_secret decodes a stored Tor private key into its seed and public key halves.
fn decoded_onion_secret(private_key string) ![]u8 {
	encoded := private_key.trim_space()
	if !encoded.starts_with('ED25519-V3:') {
		return error('onion private key has no ED25519-V3 prefix')
	}
	return decode_onion_secret(encoded['ED25519-V3:'.len..])!
}

// onion_secret_key_file renders a stored private key in Tor's hs_ed25519_secret_key file format.
// The file holds the expanded secret derived from the stored seed.
pub fn onion_secret_key_file(private_key string) ![]u8 {
	secret := decoded_onion_secret(private_key)!
	mut expanded := sha512.sum512(secret[..ed25519.seed_size])
	expanded[0] &= 248
	expanded[31] &= 63
	expanded[31] |= 64
	mut content := '== ed25519v1-secret: type0 =='.bytes()
	content << u8(0)
	content << u8(0)
	content << u8(0)
	content << expanded
	return content
}

// onion_public_key_file renders a stored private key in Tor's hs_ed25519_public_key file format.
pub fn onion_public_key_file(private_key string) ![]u8 {
	pubkey := onion_public_key(private_key)!
	mut content := '== ed25519v1-public: type0 =='.bytes()
	content << u8(0)
	content << u8(0)
	content << u8(0)
	content << pubkey
	return content
}

// decode_onion_secret decodes a Tor private key payload.
// It rejects payloads with characters outside the standard base64 alphabet.
fn decode_onion_secret(encoded string) ![]u8 {
	if encoded.len == 0 || encoded.len % 4 != 0 {
		return error('onion private key is not valid base64')
	}
	mut padding := 0
	for ch in encoded.bytes() {
		if ch == `=` {
			padding++
			continue
		}
		if padding > 0 || !(ch.is_alnum() || ch == `+` || ch == `/`) {
			return error('onion private key is not valid base64')
		}
	}
	if padding > 2 {
		return error('onion private key is not valid base64')
	}
	secret := base64.decode(encoded)
	if secret.len != ed25519.private_key_size {
		return error('onion private key has ${secret.len} bytes, expected ${ed25519.private_key_size}')
	}
	return secret
}

// onion_hostname_for_public_key computes the v3 onion hostname for a public key.
pub fn onion_hostname_for_public_key(pubkey []u8) !string {
	if pubkey.len != ed25519.public_key_size {
		return error('onion public key has ${pubkey.len} bytes, expected ${ed25519.public_key_size}')
	}
	mut checksum_input := '.onion checksum'.bytes()
	checksum_input << pubkey
	checksum_input << u8(3)
	checksum := sha3.sum256(checksum_input)
	mut address := pubkey.clone()
	address << checksum[..2]
	address << u8(3)
	return base32.encode_to_string(address).to_lower() + '.onion'
}

// generate_onion_identity creates a fresh onion identity for a service without storing it.
pub fn generate_onion_identity(service_uid string) !OnionIdentity {
	_, private_key := ed25519.generate_key()!
	encoded := 'ED25519-V3:' + base64.encode(private_key)
	hostname := onion_hostname_for_public_key(private_key[ed25519.seed_size..])!
	return OnionIdentity{
		service_uid: service_uid
		private_key: encoded
		hostname:    hostname
	}
}

// ensure_onion_identity returns the stored identity or creates and stores a new one.
// Existing identities are never regenerated, so hostnames survive redeployments.
pub fn (mut c Client) ensure_onion_identity(service_uid string) !OnionIdentity {
	if identity := c.onion_identity(service_uid) {
		return identity
	}
	identity := generate_onion_identity(service_uid)!
	results := c.execute('INSERT INTO onion_identities (service_uid, private_key, hostname) VALUES (?, ?, ?)',
		[
			Param(identity.service_uid),
			Param(identity.private_key),
			Param(identity.hostname),
		])!
	if results.len == 1 && results[0].rows_affected == 1 {
		return identity
	}
	// A concurrent writer may have stored an identity first.
	// Prefer the stored one so every caller agrees on the hostname.
	return c.onion_identity(service_uid)!
}

pub fn (c Client) onion_identity(service_uid string) !OnionIdentity {
	rows := c.query('SELECT service_uid, private_key, hostname FROM onion_identities WHERE service_uid = ?',
		[Param(service_uid)])!
	if rows.values.len == 0 {
		return error('onion identity not found: ${service_uid}')
	}
	return onion_identity_from_row(rows.values[0])!
}

pub fn (c Client) onion_identities() ![]OnionIdentity {
	rows := c.query('SELECT service_uid, private_key, hostname FROM onion_identities ORDER BY service_uid',
		[])!
	mut identities := []OnionIdentity{cap: rows.values.len}
	for row in rows.values {
		identities << onion_identity_from_row(row)!
	}
	return identities
}

fn onion_identity_from_row(row []json2.Any) !OnionIdentity {
	if row.len != 3 {
		return error('onion identity row has ${row.len} columns, expected 3')
	}
	return OnionIdentity{
		service_uid: text(row[0])
		private_key: text(row[1])
		hostname:    text(row[2])
	}
}
