#!/bin/bash
# Sourced by build-app.sh. The key belongs to this installation, never to git.
: "${stage:?}" "${bundle:?}" "${destination:?}"
signing="${LIGHTAGENT_SIGNING_DIR:-$HOME/Library/Application Support/LightAgent Signing}"
key="$signing/private.pem"
cert="$signing/certificate.pem"

prepare_signer() {
    local arch digest tool version=0.29.0
    case "$(uname -m)" in
        arm64) arch=aarch64; digest=d1a532150adaf90048260d76359261aa716abafc45c53c5dc18845029184334a ;;
        x86_64) arch=x86_64; digest=14ef11bedd51a8d95eafd767939ae96d5900e5a61511bef75bb21db6e7c74140 ;;
        *) echo "Unsupported build machine" >&2; return 1 ;;
    esac
    tool="apple-codesign-$version-$arch-apple-darwin.tar.gz"
    local cache="$HOME/Library/Caches/local.lightagent.build"
    mkdir -p "$cache"
    if ! echo "$digest  $cache/$tool" | shasum -a 256 -c --status 2>/dev/null; then
        curl --proto '=https' --proto-redir '=https' -fLsS --max-time 120 \
            "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/$version/$tool" \
            -o "$stage/tool.tar.gz"
        echo "$digest  $stage/tool.tar.gz" | shasum -a 256 -c
        mv "$stage/tool.tar.gz" "$cache/$tool"
    fi
    cp "$cache/$tool" "$stage/signer.tar.gz"
    echo "$digest  $stage/signer.tar.gz" | shasum -a 256 -c
    tar -xzf "$stage/signer.tar.gz" -C "$stage" --strip-components 1
}

create_identity() (
    umask 077
    mkdir -p "$(dirname "$signing")"
    mkdir "$signing"
    # No system trust changes. The designated requirement pins this certificate.
    /usr/bin/openssl req -x509 -nodes -newkey rsa:3072 -days 7300 \
        -subj "/CN=LightAgent Local Code Signing" -config /dev/fd/3 -extensions sign \
        -keyout "$signing/new.pem" -out "$cert" 3<<'CONFIG'
[req]
distinguished_name=dn
[dn]
[sign]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CONFIG
    /usr/bin/openssl pkcs8 -topk8 -nocrypt -in "$signing/new.pem" -out "$key"
    rm "$signing/new.pem"
)

sign_app() {
    prepare_signer
    if [[ ! -e "$signing" ]]; then
        if [[ -e "$HOME/Applications/LightAgent.app" ]] &&
            codesign -dr- "$HOME/Applications/LightAgent.app" 2>&1 | grep -q 'certificate '; then
            echo "Existing signed installation. Restore the original signing directory first." >&2
            exit 1
        fi
        create_identity
    fi
    [[ -s "$key" && -s "$cert" && ! -L "$signing" && ! -L "$key" && ! -L "$cert" ]] || {
        echo "Incomplete signing identity in $signing. Restore it from backup." >&2
        exit 1
    }
    [[ -O "$key" && -O "$signing" && "$(stat -f %Lp "$signing")" == 700 && "$(stat -f %Lp "$key")" == 600 ]] || {
        echo "Signing directory must be private (0700) and key permissions must be 0600." >&2
        exit 1
    }
    "$stage/rcodesign" sign -C /dev/null --pem-file "$key" --pem-file "$cert" \
        --timestamp-url none --code-signature-flags runtime "$bundle"
}

package_update() {
    local name
    name="LightAgent-macOS-$(uname -m).zip"
    ditto -c -k --keepParent --norsrc "$bundle" "$stage/$name"
    /usr/bin/openssl dgst -sha256 -sign "$key" -out "$stage/$name.sig" "$stage/$name"
    mv "$stage/$name" "$stage/$name.sig" "$destination/"
}
