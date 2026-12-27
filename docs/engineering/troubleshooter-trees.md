# Widget troubleshooting

Use the administrator configuration console, batch 14, R21-F70. Name the setting `widget.12` for web widget ID 12. The widget's website token is already public. Only add content approved for public use. The editor rejects unrecognized fields, disconnected steps, cycles, blank labels and more than 64 steps. Use a draft with `publish` set to false. Preview via authenticated GET `/api/v2/chartwebprem/troubleshooter-trees/{uuid}/preview?account_id={id}`. Set publish to true and save the new version to enable the flow. Disable by changing publish to false or degrading the setting.

```json
{"publish":false,"start":"check","steps":{"check":{"text":"Did restarting solve it?","choices":{"Yes":"done","No":"ask"}},"done":{"text":"You are all set.","outcome":"solved"},"ask":{"text":"Talk with our team.","outcome":"agent"}}}
```

The home screen loads an explicitly published tree without cookies. Choices stay in the current widget and are discarded on refresh. An agent request opens the existing pre-chat or messages route. No transcript is automatically attached and no contact record is created by the tree endpoint. No model receives the path. Analytics, opt-in path transfer and approved R38 guidance require separate consent and integration.
