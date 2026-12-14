defmodule Whittle.PreflightBatteryTest do
  use ExUnit.Case, async: false

  alias Whittle.Preflight

  setup do
    on_exit(fn -> Preflight.on_battery(false) end)
  end

  test "unplugged alone is what --on-battery lets through, and what's said says so" do
    unplugged = [%{name: "Plugged in", ok: false, detail: "Running on battery", next: "Plug the Mac in"}]
    low = %{name: "Battery above 50%", ok: false, detail: "20% charged", next: "Charge it to 50%"}

    assert Preflight.only_unplugged?(unplugged)
    refute Preflight.only_unplugged?([low | unplugged])
    refute Preflight.only_unplugged?([])
    assert Preflight.not_started(unplugged) =~ "add --on-battery"
    refute Preflight.not_started([low | unplugged]) =~ "--on-battery"
  end

  test "it's off unless asked, and on for as long as it's asked" do
    refute Preflight.on_battery?()
    Preflight.on_battery(true)
    assert Preflight.on_battery?()
  end
end
