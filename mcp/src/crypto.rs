use hbb_common::{
    anyhow::{anyhow, bail},
    base64::{engine::general_purpose::STANDARD, Engine},
    bytes::Bytes,
    config::RENDEZVOUS_TIMEOUT,
    protobuf::Message,
    rendezvous_proto::{rendezvous_message::Union, IdPk, KeyExchange, KxParams, RendezvousMessage},
    sha2::{Digest, Sha256},
    sodiumoxide::crypto::{
        box_,
        secretbox::{self, Key},
        sign::{self, PublicKey},
    },
    tcp::{kx_version_for, KxTranscript, KX_PARAMS_DOMAIN},
    ResultType, Stream,
};

pub fn get_rs_pk(key: &str) -> Option<PublicKey> {
    let pk = STANDARD.decode(key).ok()?;
    PublicKey::from_slice(&pk)
}

pub fn decode_id_pk(signed: &[u8], key: &PublicKey) -> ResultType<(String, [u8; 32])> {
    let (id, pk, _, _) = decode_id_pk_dtls(signed, key)?;
    Ok((id, pk))
}

pub fn decode_id_pk_dtls(
    signed: &[u8],
    key: &PublicKey,
) -> ResultType<(String, [u8; 32], String, u32)> {
    let bytes = sign::verify(signed, key).map_err(|_| anyhow!("signature mismatch"))?;
    let id_pk = IdPk::parse_from_bytes(&bytes)?;
    let pk = get_pk(&id_pk.pk).ok_or_else(|| anyhow!("invalid id pk"))?;
    Ok((id_pk.id, pk, id_pk.dtls_fingerprint, id_pk.kx_version))
}

pub fn create_symmetric_key_msg(their_pk_b: &[u8; 32]) -> (Bytes, Bytes, Key) {
    let their_pk_b = box_::PublicKey(*their_pk_b);
    let (our_pk_b, our_sk_b) = box_::gen_keypair();
    let key = secretbox::gen_key();
    let nonce = box_::Nonce([0u8; box_::NONCEBYTES]);
    let sealed = box_::seal(&key.0, &nonce, &their_pk_b, &our_sk_b);
    (our_pk_b.0.to_vec().into(), sealed.into(), key)
}

pub fn hash_password(password: &str, salt: &str, challenge: &str) -> Vec<u8> {
    let mut hasher = Sha256::new();
    hasher.update(password.as_bytes());
    hasher.update(salt.as_bytes());
    let h1 = hasher.finalize();
    let mut hasher = Sha256::new();
    hasher.update(&h1);
    hasher.update(challenge.as_bytes());
    hasher.finalize().to_vec()
}

fn get_pk(pk: &[u8]) -> Option<[u8; 32]> {
    pk.try_into().ok()
}

/// Secure `conn` against an hbbs that offers a key exchange. `Ok(None)` when the exchange ran or
/// when the server sent nothing at all within the timeout (it predates the exchange, so the
/// caller continues in the clear). `Ok(Some(msg))` when the server's first message is not a key
/// exchange: the stream stays as it was and the caller handles that message itself.
pub async fn key_exchange(conn: &mut Stream, key: &str) -> ResultType<Option<RendezvousMessage>> {
    let rs_pk = get_rs_pk(key).ok_or_else(|| anyhow!("invalid rendezvous key"))?;
    let bytes = match conn.next_timeout(RENDEZVOUS_TIMEOUT).await {
        None => return Ok(None),
        Some(Err(err)) => return Err(err.into()),
        Some(Ok(bytes)) => bytes,
    };
    let msg_in = RendezvousMessage::parse_from_bytes(&bytes)
        .map_err(|_| anyhow!("invalid rendezvous message"))?;
    let ex = match msg_in.union {
        Some(Union::KeyExchange(ex)) => ex,
        _ => return Ok(Some(msg_in)),
    };
    if ex.keys.len() != 1 {
        bail!("invalid key exchange message");
    }
    let their_pk_b = sign::verify(&ex.keys[0], &rs_pk)
        .map_err(|_| anyhow!("signature mismatch in key exchange"))?;
    let their_pk_b = get_pk(&their_pk_b)
        .ok_or_else(|| anyhow!("wrong peer public key length in key exchange"))?;
    // The signed X25519 high bit marks servers that sign their parameters. X25519 ignores that
    // bit, so the key stays as signed; the transcript and KxParams carry it the same way.
    if their_pk_b[31] & 0x80 != 0 || !ex.signed_params.is_empty() {
        let params = sign::verify(&ex.signed_params, &rs_pk)
            .ok()
            .and_then(|signed| {
                let params = signed.strip_prefix(KX_PARAMS_DOMAIN)?;
                KxParams::parse_from_bytes(params).ok()
            })
            .ok_or_else(|| anyhow!("missing or invalid signed key exchange parameters"))?;
        if params.pk[..] != their_pk_b[..] || params.version != ex.version {
            bail!("key exchange version or public key does not match its signature");
        }
    }
    let (asym, sym, key) = create_symmetric_key_msg(&their_pk_b);
    let picked = kx_version_for(ex.version);
    let mut msg_out = RendezvousMessage::new();
    msg_out.set_key_exchange(KeyExchange {
        keys: vec![asym.clone(), sym],
        version: picked,
        ..Default::default()
    });
    conn.send(&msg_out).await?;
    conn.set_negotiated_key(
        key,
        true,
        &KxTranscript {
            initiator_pk: &asym,
            responder_pk: &their_pk_b,
            advertised: ex.version,
            picked,
        },
    )?;
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::sodiumoxide;

    #[test]
    fn default_rs_pub_key_decodes() {
        assert!(get_rs_pk(hbb_common::config::RS_PUB_KEY).is_some());
    }

    #[test]
    fn decode_id_pk_dtls_round_trip() {
        let (pk, sk) = sodiumoxide::crypto::sign::gen_keypair();
        let id_pk = hbb_common::rendezvous_proto::IdPk {
            id: "123456789".to_owned(),
            pk: vec![7u8; 32].into(),
            dtls_fingerprint: "fp".to_owned(),
            kx_version: 1,
            ..Default::default()
        };
        let signed = sodiumoxide::crypto::sign::sign(&id_pk.write_to_bytes().unwrap(), &sk);
        let (id, their_pk, fp, kx) = decode_id_pk_dtls(&signed, &pk).unwrap();
        assert_eq!(
            (id.as_str(), their_pk, fp.as_str(), kx),
            ("123456789", [7u8; 32], "fp", 1)
        );
    }

    #[test]
    fn decode_id_pk_rejects_bad_signature() {
        let (pk, _sk) = sodiumoxide::crypto::sign::gen_keypair();
        assert!(decode_id_pk(&[0u8; 64], &pk).is_err());
    }

    #[test]
    fn hash_password_matches_double_sha256() {
        // h1 = SHA256("pw" || "salt"); out = SHA256(h1 || "challenge")
        let expected = [
            0x4b, 0x17, 0x2e, 0x57, 0x77, 0xfc, 0x5b, 0xd7, 0x3d, 0x5b, 0xf2, 0x13, 0x90, 0x55,
            0x92, 0x1b, 0x7b, 0xc4, 0x59, 0xbc, 0xba, 0xfd, 0x73, 0xf3, 0xfc, 0x42, 0x45, 0x9f,
            0x4e, 0xa4, 0x8a, 0x64,
        ];
        assert_eq!(hash_password("pw", "salt", "challenge"), expected.to_vec());
    }

    #[test]
    fn create_symmetric_key_msg_is_sealed_for_peer() {
        let (their_pk_b, their_sk_b) = sodiumoxide::crypto::box_::gen_keypair();
        let (our_pk, sealed, key) = create_symmetric_key_msg(&their_pk_b.0);
        let decoded = hbb_common::tcp::Encrypt::decode(&sealed, &our_pk, &their_sk_b).unwrap();
        assert_eq!(decoded.0, key.0);
    }
}
