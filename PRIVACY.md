# Saush privacy policy

Effective December 10, 2026. Saush is a terminal app developed by Sau Sheong Chang. You can use the local shell without creating an account.

## Hand and model providers

When you use Hand, it sends your prompt and conversation context directly to the model endpoint you configure. Context can include project file contents and shell command output that Hand reads while working. The endpoint receives your IP address and, if configured, your API credential for authentication. The Saush developer does not receive or retain your Hand requests or responses. Your provider controls its own logging, retention, and use of requests. Check its policy before sending sensitive content, or use an endpoint you control.

Saush stores the endpoint, model ID, and optional API key in the device Keychain. To remove them, open **Settings → Hand Settings → Clear Settings**. You can remove project files and local Hand session data from the guest filesystem. Clearing local data does not delete a provider’s records. Contact the provider about those records.

## Terminal, files, and permissions

Shell files and configuration live in the app’s local Linux filesystem. SSH and SFTP connect to the host you select. The host receives the commands, authentication information used by the protocol, and files you send. Its operator controls its logs. Files selected for upload and files shared after download go to the destination you choose. Guest programs can also make network requests. If you grant location permission, guest programs can request location through the guest device interface. You can revoke permission in iOS Settings.

## Analytics, diagnostics, and support

Saush includes no advertising or third-party analytics SDK and does not track users across apps or websites. Apple operates App Store analytics, crash reporting, and TestFlight. Apple can make diagnostics available to the developer under its sharing settings and TestFlight terms. TestFlight automatically shares crash reports. If you send feedback or contact support, the developer receives the message, any contact details you provide, and any attachments you include to investigate your report. Please omit API keys, passwords, and private terminal output. Public GitHub issues are visible to others.

## Contact

For privacy questions or to request deletion of support information you supplied, email sausheong@sausheong.com. For data held by an SSH host, model provider, or other service you use through Saush, contact that service directly.
