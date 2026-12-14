import Config

# whittle tui draws with Breeze. Its render cache gets a fixed size, so it
# doesn't need os_mon to size itself, or log that it has none.
config :back_breeze, render_cache_max_memory_bytes: 64 * 1_024 * 1_024
