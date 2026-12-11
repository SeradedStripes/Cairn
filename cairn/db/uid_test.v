module db

fn test_uid_alphabet() {
	assert uid_alphabet.len == 32
	for excluded in ['i', 'l', 'o', 'u'] {
		assert !uid_alphabet.contains(excluded)
	}
}

fn test_new_uid_format_and_uniqueness() {
	mut seen := map[string]bool{}
	for _ in 0 .. 1000 {
		uid := new_uid()!
		assert uid.len == uid_length
		for ch in uid {
			assert uid_alphabet.contains(ch.ascii_str())
		}
		assert !seen[uid]
		seen[uid] = true
	}
}
