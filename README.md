# maki-keenable

Web search and page reading for [Maki](https://github.com/tontinton/maki), backed by [Keenable](https://keenable.ai). It works without an API key.

## Install

Add the package to `~/.config/maki/init.lua` and turn off the built-in web tools, so the model has one of each:

```lua
maki.pack.add({ "https://github.com/keenableai/maki-keenable" })

maki.setup({
  plugins = {
    websearch = { enabled = false },
    webfetch = { enabled = false },
  },
})
```

If you already call `maki.setup`, add the two `plugins` entries to it. Then restart Maki and approve the package. It needs Maki 0.8.2 or newer.

## Tools

| Tool | What it does |
| --- | --- |
| `web_search` | Returns titles, URLs, dates and snippets. Options: `num_results` (1-20, default 8) and `site`. |
| `web_fetch` | Returns one public page as markdown. |

## API key (optional)

Without a key, requests are rate-limited per IP address. For higher limits, create a key in the [Keenable console](https://app.keenable.ai/console/api-keys) and set it before you start Maki:

```sh
export KEENABLE_API_KEY="your-key"
```

If the key is rejected, the tool shows the error. It does not fall back to keyless requests.

## Permissions

- `net`, limited to `api.keenable.ai`: search queries and the URLs you fetch are sent there.
- `env`: reads `KEENABLE_API_KEY`.

## Tests

`python3 tests/run.py /path/to/maki` runs both tools in a real Maki with a scripted model. It makes live keyless requests to Keenable.

## License

MIT
