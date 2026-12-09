# Sourced by Alpine's login shell. Keep package changes in the guest APK database.
if [ ! -e /var/lib/saush/hand-tools-v2 ] && [ "$(id -u)" = 0 ]; then
    case "$(cat /etc/alpine-release 2>/dev/null)" in
        3.19.*)
            if [ "$(apk --print-arch)" = x86 ]; then
                if (command -v bash >/dev/null && command -v git >/dev/null && command -v ssh >/dev/null && command -v sftp >/dev/null && command -v scp >/dev/null) ||
                    apk --wait 30 --no-network --repositories-file /dev/null \
                        --repository /opt/saush-hand/alpine-3.19 add bash git openssh-client-default; then
                    mkdir -p /var/lib/saush && touch /var/lib/saush/hand-tools-v2
                fi
            fi
            ;;
    esac
fi
