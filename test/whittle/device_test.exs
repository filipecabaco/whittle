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

  # A model for an iPhone, made from the Mac's: in test_helper.exs, as CollectionTest uses it too.
  def phone_model(changes \\ %{}), do: Whittle.TestEnv.phone_model(changes)

  defmodule Phone do
    @moduledoc "What an iPhone app would hand Whittle."
    def reading("battery"), do: {:ok, %{"level" => 0.3, "state" => "charging", "low_power" => false}}
    def reading("steps"), do: {:ok, %{"steps" => 6370}}
    def reading("disk"), do: {:ok, %{"free" => 88_000_000_000, "total" => 255_000_000_000}}
    def reading("calendar"), do: {:ok, %{"events" => 3, "next_in_minutes" => 95}}
    def reading("network"), do: {:ok, %{"kind" => "wifi", "metered" => false}}
    def reading("memory"), do: raise("the app broke")
    def reading("sleep"), do: {:ok, %{"minutes" => 432}}
    def reading("heart"), do: {:ok, %{"bpm" => 58}}
    def reading("photos"), do: {:ok, %{"photos" => 1240, "videos" => 31, "favourites" => 12, "limited" => true}}
    def reading("lights"), do: {:ok, %{"on" => 2, "total" => 5}}
    def reading("locks"), do: {:ok, %{"locked" => 1, "total" => 2}}
    def reading("indoors"), do: {:ok, %{"degrees" => [21.5, 19.0]}}
    def reading("playing"), do: {:ok, %{"playing" => true, "title" => "Song", "artist" => "Band"}}
    def reading("focus"), do: {:ok, %{"focused" => true}}
    def reading("activity"), do: {:ok, %{"now" => "flying"}}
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

  test "a model that only reads turns down what would change something, rather than show a reading" do
    kit = phone_model()
    assert Whittle.Kit.picked(kit, "Turn off low power mode", fn _, _ -> "battery" end) == "none"
    assert Whittle.Kit.picked(kit, "please lock the door", fn _, _ -> "battery" end) == "none"
    assert Whittle.Kit.picked(kit, "is low power mode on", fn _, _ -> "battery" end) == "battery"
  end

  test "each device reads its own list" do
    assert Index.url() =~ "/index.json"
    Application.put_env(:whittle, :device, "iphone")
    assert Index.url() =~ "/iphone.json"
    assert Index.file("iphone") == "iphone.json" and Index.file("mac") == "index.json"
  end

  test "a model in format 4 is read, and one newer still isn't" do
    assert Index.readable?(%{"format" => 2})
    assert Index.readable?(%{"format" => 3})
    assert Index.readable?(%{"format" => 4})
    refute Index.readable?(%{"format" => 5})
  end

  test "an iPhone's readings come from its app, laid out as a Mac's are" do
    Application.put_env(:whittle, :device, "iphone")
    Application.put_env(:whittle, :phone_readings, Phone)

    assert "steps" in Readings.names() and "swap" not in Readings.names()
    assert Readings.mentioned("how many steps have I walked") == ["steps"]

    assert {:numbers, %{title: "Battery", value: "30%, charging, Low Power Mode off", fraction: 0.3}} = Readings.read("battery")
    assert {:numbers, %{title: "Steps today", value: "6,370"}} = Readings.read("steps")
    assert {:numbers, %{title: "Storage", value: "88 GB free, of 255 GB"}} = Readings.read("disk")
    assert {:numbers, %{value: "3, the next in 1 h 35 min"}} = Readings.read("calendar")
    assert {:numbers, %{title: "Network", value: "Wi-Fi, not metered"}} = Readings.read("network")

    assert {:numbers, %{value: "7 h 12 min"}} = Readings.read("sleep")
    assert {:numbers, %{value: "58 bpm"}} = Readings.read("heart")
    assert {:numbers, %{value: "1,240, 31 videos, 12 favourites, of those you shared with the app"}} = Readings.read("photos")
    assert {:numbers, %{value: "2 of 5"}} = Readings.read("lights")
    assert {:numbers, %{title: "Locks", value: "1 of 2 unlocked"}} = Readings.read("locks")
    assert {:numbers, %{value: "21.5 °C, 19.0 °C"}} = Readings.read("indoors")
    assert {:numbers, %{title: "Playing", value: "Song, by Band"}} = Readings.read("playing")
    assert {:numbers, %{title: "Focus", value: "on"}} = Readings.read("focus")
    assert Whittle.Readings.Phone.needs("lights") == "home" and Whittle.Readings.Phone.needs("battery") == nil

    # What the app can't or won't read is unknown, never guessed, and never crashes Whittle.
    assert {:numbers, %{title: "Doing now", value: "–"}} = Readings.read("activity")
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
