defmodule Whittle.DeviceTest do
  @moduledoc "Models for a Mac and for an iPhone: each device lists, adds and asks only its own."
  # The device is set for the whole of Whittle, so these don't run beside others.
  use ExUnit.Case, async: false
  alias Whittle.{Device, Index, Models, Readings, Share}

  @fixtures Path.expand("../fixtures/models", __DIR__)

  setup do
    dir = Whittle.TestEnv.home("device")
    on_exit(fn -> Application.delete_env(:whittle, :device) end)
    on_exit(fn -> Application.delete_env(:whittle, :phone_readings) end)
    {:ok, dir: dir}
  end

  # A model for an iPhone, made from the Mac's: it reads the phone instead.
  def phone_model(changes \\ %{}) do
    Path.join([@fixtures, "mac", "model.json"])
    |> File.read!()
    |> JSON.decode!()
    |> Map.merge(%{
      "name" => "iphone",
      "about" => "this iPhone: its battery, storage and steps",
      "devices" => ["iphone"],
      "format" => 2,
      "words" => ["iphone", "phone"],
      "names" => ["iphone", "phone", "battery", "steps"],
      "commands" => [
        %{"name" => "battery", "about" => "battery left", "read" => ["battery"]},
        %{"name" => "steps", "about" => "steps today", "read" => ["steps"]}
      ],
      "examples" => [["how much battery is left", "battery"], ["how many steps have I taken", "steps"]]
    })
    |> Map.merge(changes)
  end

  defmodule Phone do
    @moduledoc "What an iPhone app would hand Whittle."
    def reading("battery"), do: {:ok, %{"level" => 0.3, "state" => "charging", "low_power" => false}}
    def reading("steps"), do: {:ok, %{"steps" => 6370}}
    def reading("disk"), do: {:ok, %{"free" => 88_000_000_000, "total" => 255_000_000_000}}
    def reading("calendar"), do: {:ok, %{"events" => 3, "next_in_minutes" => 95}}
    def reading("network"), do: {:ok, %{"kind" => "wifi", "metered" => false}}
    def reading("memory"), do: raise("the app broke")
    def reading(_), do: {:error, :not_allowed}
  end

  test "a Mac, unless the app says it's an iPhone" do
    assert Device.current() == "mac"
    Application.put_env(:whittle, :device, "iphone")
    assert Device.current() == "iphone" and Device.phone?()
    Application.put_env(:whittle, :device, "toaster")
    assert Device.current() == "mac"
  end

  test "a model that says no devices is for a Mac, as every model was" do
    assert Device.of(%{"name" => "x"}) == ["mac"]
    assert Device.for?(%{"name" => "x"}, "mac")
    refute Device.for?(%{"name" => "x"}, "iphone")
    assert Device.for?(%{"devices" => ["mac", "iphone"]}, "iphone")
  end

  test "devices are checked, and one not for a Mac needs a format older Whittles refuse" do
    assert {:ok, _} = phone_model() |> JSON.encode!() |> Share.check()
    assert {:ok, _} = phone_model(%{"devices" => ["mac", "iphone"], "format" => nil}) |> JSON.encode!() |> Share.check()

    assert {:error, why} = phone_model(%{"format" => nil}) |> JSON.encode!() |> Share.check()
    assert why =~ "only for iPhone" and why =~ ~s("format": 2)

    assert {:error, why} = phone_model(%{"devices" => ["android"]}) |> JSON.encode!() |> Share.check()
    assert why =~ "names a device Whittle doesn't know"

    assert {:error, _} = phone_model(%{"devices" => []}) |> JSON.encode!() |> Share.check()
    assert {:error, _} = phone_model(%{"devices" => "iphone"}) |> JSON.encode!() |> Share.check()
    assert {:error, _} = phone_model(%{"devices" => ["iphone", "iphone"]}) |> JSON.encode!() |> Share.check()
  end

  test "a model for an iPhone isn't added to a Mac, nor one for a Mac to an iPhone" do
    assert {:error, why} = Share.add(phone_model())
    assert why =~ "iphone is a model for iPhone, and this is a Mac"
    assert {:error, _} = Models.find("iphone")

    Application.put_env(:whittle, :device, "iphone")
    mac = Path.join([@fixtures, "mac", "model.json"]) |> File.read!() |> JSON.decode!()
    assert {:error, why} = Share.add(mac)
    assert why =~ "mac is a model for Mac, and this is an iPhone"

    assert {:ok, "Added iphone." <> _} = Share.add(phone_model())
    assert {:ok, %{"name" => "iphone"}} = Models.find("iphone")
  end

  test "one there already, for another device, is left alone: not listed or asked" do
    Application.put_env(:whittle, :device, "iphone")
    {:ok, _} = Share.add(phone_model())
    assert "iphone" in Enum.map(Models.all(), & &1["name"])

    Application.delete_env(:whittle, :device)
    refute "iphone" in Enum.map(Models.all(), & &1["name"])
  end

  test "each device reads its own list" do
    assert Index.url() =~ "/index.json"
    Application.put_env(:whittle, :device, "iphone")
    assert Index.url() =~ "/iphone.json"
    assert Index.file("iphone") == "iphone.json" and Index.file("mac") == "index.json"
  end

  test "a model in format 2 is read, and one newer still isn't" do
    assert Index.readable?(%{"format" => 2})
    refute Index.readable?(%{"format" => 3})
  end

  test "an iPhone's readings come from its app, laid out as a Mac's are" do
    Application.put_env(:whittle, :device, "iphone")
    Application.put_env(:whittle, :phone_readings, Phone)

    assert "steps" in Readings.names() and "swap" not in Readings.names()
    assert Readings.mentioned("how many steps have I walked") == ["steps"]

    assert {:numbers, %{title: "Battery", value: "30%, charging", fraction: 0.3}} = Readings.read("battery")
    assert {:numbers, %{title: "Steps today", value: "6,370"}} = Readings.read("steps")
    assert {:numbers, %{title: "Storage", value: "88.0 GB free of 255.0 GB"}} = Readings.read("disk")
    assert {:numbers, %{value: "3, the next in 1 h 35 min"}} = Readings.read("calendar")
    assert {:status, "Network", "Wi-Fi"} = Readings.read("network")

    # What the app can't or won't read is unknown, never guessed, and never crashes Whittle.
    assert {:numbers, %{title: "Memory", value: "–"}} = Readings.read("memory")
    assert {:numbers, %{title: "Reminders open", value: "–"}} = Readings.read("reminders")
    assert {:numbers, %{value: "–"}} = Readings.read("swap")
  end

  test "with no app to read it, an iPhone reading is unknown" do
    Application.put_env(:whittle, :device, "iphone")
    assert {:numbers, %{title: "Battery", value: "–"}} = Readings.read("battery")
  end

  test "a Mac reads as it always did" do
    assert "swap" in Readings.names() and "steps" not in Readings.names()
    assert "steps" in Readings.everywhere() and "swap" in Readings.everywhere()
  end
end
