package ovpn

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/des"
	"crypto/pbkdf2"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/pem"
	"errors"
	"fmt"
	"hash"

	"golang.org/x/crypto/scrypt"
)

// ErrPassword is returned when Config.Key is encrypted and Config.KeyPassword is empty or wrong.
var ErrPassword = errors.New("ovpn: the private key needs its password")

const (
	maxDerivationWork   = 1 << 26
	maxDerivationMemory = 1 << 30
)

var (
	oidPBES2      = asn1.ObjectIdentifier{1, 2, 840, 113549, 1, 5, 13}
	oidPBKDF2     = asn1.ObjectIdentifier{1, 2, 840, 113549, 1, 5, 12}
	oidScrypt     = asn1.ObjectIdentifier{1, 3, 6, 1, 4, 1, 11591, 4, 11}
	oidHMACSHA1   = asn1.ObjectIdentifier{1, 2, 840, 113549, 2, 7}
	oidHMACSHA256 = asn1.ObjectIdentifier{1, 2, 840, 113549, 2, 9}
	oidHMACSHA512 = asn1.ObjectIdentifier{1, 2, 840, 113549, 2, 11}
	oidAES128CBC  = asn1.ObjectIdentifier{2, 16, 840, 1, 101, 3, 4, 1, 2}
	oidAES192CBC  = asn1.ObjectIdentifier{2, 16, 840, 1, 101, 3, 4, 1, 22}
	oidAES256CBC  = asn1.ObjectIdentifier{2, 16, 840, 1, 101, 3, 4, 1, 42}
	oidDES3CBC    = asn1.ObjectIdentifier{1, 2, 840, 113549, 3, 7}
)

type encryptedKey struct {
	Algorithm pkix.AlgorithmIdentifier
	Data      []byte
}

type pbes2Params struct {
	Derivation pkix.AlgorithmIdentifier
	Scheme     pkix.AlgorithmIdentifier
}

type pbkdf2Params struct {
	Salt       []byte
	Iterations int
	KeyLength  int                      `asn1:"optional"`
	PRF        pkix.AlgorithmIdentifier `asn1:"optional"`
}

type scryptParams struct {
	Salt      []byte
	N, R, P   int
	KeyLength int `asn1:"optional"`
}

var errKeyEncryption = errors.New("ovpn: the encryption of the private key is not supported")

func decryptKey(data []byte, password string) ([]byte, error) {
	block := findPEM(data, func(b *pem.Block) bool { return b.Type == "ENCRYPTED PRIVATE KEY" || b.Headers["DEK-Info"] != "" })
	if block == nil {
		return data, nil
	}
	if password == "" {
		return nil, ErrPassword
	}
	if block.Type != "ENCRYPTED PRIVATE KEY" {
		der, err := x509.DecryptPEMBlock(block, []byte(password))
		if err != nil {
			return nil, ErrPassword
		}
		return pem.EncodeToMemory(&pem.Block{Type: block.Type, Bytes: der}), nil
	}
	der, err := decryptPKCS8(block.Bytes, password)
	if err != nil {
		return nil, err
	}
	if _, err := x509.ParsePKCS8PrivateKey(der); err != nil {
		return nil, ErrPassword
	}
	return pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}), nil
}

func decryptPKCS8(der []byte, password string) ([]byte, error) {
	unmarshal := func(b []byte, v any) error {
		if _, err := asn1.Unmarshal(b, v); err != nil {
			return fmt.Errorf("ovpn: encrypted private key: %w", err)
		}
		return nil
	}
	var key encryptedKey
	if err := unmarshal(der, &key); err != nil {
		return nil, err
	}
	if !key.Algorithm.Algorithm.Equal(oidPBES2) {
		return nil, errKeyEncryption
	}
	var params pbes2Params
	if err := unmarshal(key.Algorithm.Parameters.FullBytes, &params); err != nil {
		return nil, err
	}
	var iv []byte
	if err := unmarshal(params.Scheme.Parameters.FullBytes, &iv); err != nil {
		return nil, err
	}
	size, newBlock := 0, aes.NewCipher
	switch {
	case params.Scheme.Algorithm.Equal(oidAES128CBC):
		size = 16
	case params.Scheme.Algorithm.Equal(oidAES192CBC):
		size = 24
	case params.Scheme.Algorithm.Equal(oidAES256CBC):
		size = 32
	case params.Scheme.Algorithm.Equal(oidDES3CBC):
		size, newBlock = 24, des.NewTripleDESCipher
	default:
		return nil, errKeyEncryption
	}
	var secret []byte
	switch {
	case params.Derivation.Algorithm.Equal(oidPBKDF2):
		var kdf pbkdf2Params
		if err := unmarshal(params.Derivation.Parameters.FullBytes, &kdf); err != nil {
			return nil, err
		}
		var h func() hash.Hash
		switch {
		case len(kdf.PRF.Algorithm) == 0 || kdf.PRF.Algorithm.Equal(oidHMACSHA1):
			h = sha1.New
		case kdf.PRF.Algorithm.Equal(oidHMACSHA256):
			h = sha256.New
		case kdf.PRF.Algorithm.Equal(oidHMACSHA512):
			h = sha512.New
		default:
			return nil, errKeyEncryption
		}
		if kdf.Iterations < 1 || kdf.Iterations > maxDerivationWork {
			return nil, errKeyEncryption
		}
		var err error
		if secret, err = pbkdf2.Key(h, password, kdf.Salt, kdf.Iterations, size); err != nil {
			return nil, errKeyEncryption
		}
	case params.Derivation.Algorithm.Equal(oidScrypt):
		var kdf scryptParams
		if err := unmarshal(params.Derivation.Parameters.FullBytes, &kdf); err != nil {
			return nil, err
		}
		if kdf.N < 2 || kdf.R < 1 || kdf.P < 1 || kdf.N > maxDerivationWork/kdf.R/kdf.P || kdf.N > maxDerivationMemory/128/kdf.R {
			return nil, errKeyEncryption
		}
		var err error
		if secret, err = scrypt.Key([]byte(password), kdf.Salt, kdf.N, kdf.R, kdf.P, size); err != nil {
			return nil, errKeyEncryption
		}
	default:
		return nil, errKeyEncryption
	}
	block, err := newBlock(secret)
	if err != nil {
		return nil, errKeyEncryption
	}
	if len(iv) != block.BlockSize() || len(key.Data) == 0 || len(key.Data)%block.BlockSize() != 0 {
		return nil, errors.New("ovpn: the encrypted private key is damaged")
	}
	out := make([]byte, len(key.Data))
	cipher.NewCBCDecrypter(block, iv).CryptBlocks(out, key.Data)
	pad := int(out[len(out)-1])
	if pad == 0 || pad > block.BlockSize() {
		return nil, ErrPassword
	}
	for _, b := range out[len(out)-pad:] {
		if int(b) != pad {
			return nil, ErrPassword
		}
	}
	return out[:len(out)-pad], nil
}
