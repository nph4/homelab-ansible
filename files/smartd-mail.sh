#!/bin/sh
# Run by smartd (-M exec) for each warning: mails it through msmtp and logs the result.
# Managed by homelab-ansible (playbooks/smart-alerts.yml)
subject="[$(hostname)] ${SMARTD_SUBJECT:-SMART warning}"
if {
  printf 'To: %s\nFrom: %s disk alerts <%s>\nSubject: %s\nDate: %s\n' \
    "$(cat /etc/smartd-mail-to)" "$(hostname)" "$(sed -n 's/^from //p' /etc/msmtprc)" "$subject" "$(date -R)"
  printf 'Content-Type: text/plain; charset=utf-8\n\n%s\n' "${SMARTD_FULLMESSAGE:-$SMARTD_MESSAGE}"
} | msmtp -C /etc/msmtprc -t; then
  logger -t smartd-mail "sent: $subject"
else
  logger -t smartd-mail -p daemon.err "FAILED: $subject"
  exit 1
fi
