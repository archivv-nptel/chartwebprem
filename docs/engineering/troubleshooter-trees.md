# Widget troubleshooting

Use the administrator configuration console, batch 14, R21-F70. Name the setting `widget.12` for web widget ID 12. The widget's website token is already public. Only add content approved for public use. The editor rejects unrecognized fields, disconnected steps, cycles, blank labels and more than 64 steps. Use a draft with `publish` set to false. Preview via authenticated GET `/api/v2/chartwebprem/troubleshooter-trees/{uuid}/preview?account_id={id}`. Set publish to true and save the new version to enable the flow. Disable by changing publish to false or degrading the setting.

```json
{"publish":false,"start":"check","steps":{"check":{"text":"Did restarting solve it?","choices":{"Yes":"done","No":"ask"}},"done":{"text":"You are all set.","outcome":"solved"},"ask":{"text":"Talk with our team.","outcome":"agent"}}}
```

The home screen loads an explicitly published tree without cookies. By default the choices stay in memory and disappear on refresh. An agent request opens the existing pre-chat or messages route. No transcript is automatically attached and no contact record is created by the tree endpoint. No model receives the path. R05 publishing, analytics and approved R38 guidance require separate integration.


## Editing and resuming

Select **Edit decision tree**. Add a step for each question, solution or agent option and choose a destination for every answer. Apply the tree to the form, review its JSON, and save. Closing the editor without applying preserves the prior payload. The server repeats validation before accepting the graph. Publishing remains opt-in.

A visitor can choose to remember their position for 30 minutes in this tab. The widget stores only step IDs, version and expiry scoped by the website token. It validates every transition again after reload. Switching versions, clearing consent or requesting an agent discards saved progress. Storage failures leave the rest of the widget usable.

The visitor can explicitly copy the public step messages to an editable chat draft before opening chat. This one-use draft expires after two minutes. It stays in memory and never bypasses pre-chat requirements. The visitor must send it themselves. No answers are sent to a model or an analytics endpoint.
