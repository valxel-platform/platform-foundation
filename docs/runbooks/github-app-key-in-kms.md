# GitHub App key in KMS

The delivery GitHub App's private key acts for the SDLC tool in every product org; the provisioning
App's creates repositories. Each lives in KMS as a sign-only key (`alias/valxel-sdlc-github-app` and
`alias/valxel-sdlc-github-provisioner-app`, `tofu/live/aws-tools/main.tf`): the tool and its provisioner
ask KMS to sign their App JWTs and never hold the key. Do the steps below for each. In live delivery, the tool's strict mode refuses a PEM or key file
(`VALXEL_GITHUB_APP_KMS_KEY_ID` must be set, nothing else).

OpenTofu creates the key empty (`origin EXTERNAL`). You import GitHub's PEM into it by hand, so the key
material never passes through OpenTofu, its state or CI.

## 1. Create the empty key

Apply `tofu/live/aws-tools`. The keys are in `PendingImport`, and the tool can't sign with them yet: its
strict mode fails the GitHub App check until step 2 is done.

```sh
KEY=$(tofu -chdir=tofu/live/aws-tools output -raw github_app_kms_key_arn)   # or github_provisioner_app_kms_key_arn
```

## 2. Import the key material

Do this on a trusted workstation, in a temporary directory you delete afterwards. You need the App's
PEM: generate a new one in the App's settings on GitHub (it becomes the only key once you delete the old
ones in step 5).

```sh
umask 077; cd "$(mktemp -d)"

# The private key as PKCS#8 DER, which KMS imports.
openssl pkcs8 -topk8 -nocrypt -inform PEM -in app.pem -outform DER -out key.der

# A wrapping key from KMS for asymmetric key material.
aws kms get-parameters-for-import --key-id "$KEY" \
  --wrapping-algorithm RSA_AES_KEY_WRAP_SHA_256 --wrapping-key-spec RSA_4096 > params.json
jq -r .PublicKey params.json | base64 -d > wrapping.der
jq -r .ImportToken params.json | base64 -d > token.bin

# Wrap: a fresh AES key wraps the key material; the wrapping key wraps the AES key.
openssl rand -out aes.bin 32
openssl enc -id-aes256-wrap-pad -K "$(xxd -p -c 64 aes.bin)" -iv A65959A6 -in key.der -out material.bin
openssl pkeyutl -encrypt -in aes.bin -out aes.wrapped -inkey wrapping.der -keyform DER -pubin \
  -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256
cat aes.wrapped material.bin > wrapped.bin

aws kms import-key-material --key-id "$KEY" --encrypted-key-material fileb://wrapped.bin \
  --import-token fileb://token.bin --expiration-model KEY_MATERIAL_DOES_NOT_EXPIRE
```

Check the key matches the PEM: the two public keys must be identical.

```sh
aws kms get-public-key --key-id "$KEY" --query PublicKey --output text | base64 -d | sha256sum
openssl pkey -in app.pem -pubout -outform DER | sha256sum
```

Then delete the directory (`shred -u *` first, then `rm -r`).

## 3. Check

The chart already names the keys (`valxel-values`, from the stack), so nothing changes in the cluster:
restart the tool's pods (`kubectl -n valxel rollout restart deploy`) and check that a delivery step
that calls GitHub works, and that strict mode passes the GitHub App check.

## 4. Delete the old keys on GitHub

In the App's settings, delete every private key except the one you imported. Any copy of an old PEM is
now useless.

## Rotating

Import a new key into a new KMS key (KMS cannot replace asymmetric key material): add a second
`aws_kms_external_key`, import as above, point the cluster variable at it, then delete the old key on
GitHub and schedule the old KMS key for deletion.
