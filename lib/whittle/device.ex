defmodule Whittle.Device do
  @moduledoc """
  The kind of device Whittle runs on, and which models are for it.

  A Mac, unless the app Whittle runs in says otherwise: an iPhone app sets
  `config :whittle, device: "iphone"`, or `WHITTLE_DEVICE=iphone`. A model
  says what it's for in its model.json, as `"devices"`, such as `["iphone"]`
  or `["mac", "iphone"]`. One that doesn't say is for a Mac, as every model
  was before there was a phone to run on.

  Each device lists only its own: the shared list for a Mac is `index.json`,
  and for an iPhone `iphone.json` (see `Whittle.Index`). And a model for
  another device isn't added, or asked, wherever it came from.
  """

  @all ~w(mac iphone)

  @doc "Every kind of device a model can be for."
  def all, do: @all

  @doc "The one this is."
  def current do
    case Application.get_env(:whittle, :device) || System.get_env("WHITTLE_DEVICE") do
      d when d in @all -> d
      _ -> "mac"
    end
  end

  @doc "Whether this is an iPhone."
  def phone?, do: current() == "iphone"

  @doc "What a model is for. Saying nothing is a Mac."
  def of(%{"devices" => [_ | _] = devices}), do: devices
  def of(_), do: ["mac"]

  @doc "Whether a model is for this device, or the one named."
  def for?(model, device \\ current()), do: device in of(model)

  @doc """
  Why a model's `devices` isn't right, or nil. `format` is the model's. A model
  that isn't for a Mac needs format 2 at least, as a Whittle from before devices
  would add it to a Mac, and a newer format is what it refuses.
  """
  def wrong(m, format \\ 1)

  def wrong(%{"devices" => devices}, format) do
    cond do
      not is_list(devices) or devices == [] ->
        "should say the devices it's for as a list, such as [\"mac\"]"

      not Enum.all?(devices, &(&1 in @all)) ->
        "names a device Whittle doesn't know: it's for #{Enum.join(@all, " or ")}"

      length(Enum.uniq(devices)) != length(devices) ->
        "names a device twice"

      "mac" not in devices and format < 2 ->
        "is only for #{Enum.map_join(devices, " and ", &name/1)}, so it needs \"format\": 2, which older Whittles refuse"

      true ->
        nil
    end
  end

  def wrong(_, _), do: nil

  @doc "Why a model can't be added or asked here, or nil."
  def elsewhere(model, device \\ current()) do
    unless for?(model, device) do
      "#{model["name"] || "That model"} is a model for #{Enum.map_join(of(model), " and ", &name/1)}, and this is #{article(device)} #{name(device)}"
    end
  end

  @doc "How a device is written."
  def name("mac"), do: "Mac"
  def name("iphone"), do: "iPhone"
  def name(other), do: other

  defp article("iphone"), do: "an"
  defp article(_), do: "a"
end
