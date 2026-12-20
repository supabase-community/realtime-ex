defmodule Supabase.Realtime.Channel do
  @moduledoc """
  Represents a subscription channel for Supabase Realtime events.

  A channel narrows the scope of data flow to subscribed clients. Each channel
  is created with a topic and can hold multiple event bindings.

  ## Broadcast Options

  When creating a channel, you can pass broadcast options:

  * `broadcast: [self: true]` - Receive your own broadcast messages on this
    channel. By default, the server does not echo your broadcasts back to you.
  * `broadcast: [ack: true]` - Enable delivery confirmation for broadcasts.
    Use `broadcast_with_ack/3` and `wait_for_ack/2` to send and confirm.
  * `broadcast: [replay: [since: epoch, limit: n]]` - Enable message replay
    for missed broadcasts. Only available on private channels. The `since` value
    is a Unix epoch timestamp (integer) and `limit` is the max number of
    messages to replay (server max: 25).

  ## Presence

  * `presence: [key: "user:123"]` - Set a custom presence key for this channel.
    This key identifies the client in presence state maps.

  ## Wildcard Events

  You can subscribe to all events of a given type using `event: :all` or
  `event: "*"`. This works for both broadcast and postgres_changes bindings.

      Realtime.on(channel, "broadcast", event: "*")
      Realtime.on(channel, "postgres_changes", event: :all, schema: "public")

  ## Example

      {:ok, channel} = MyApp.Realtime.channel("room:lobby",
        broadcast: [self: true, ack: true],
        presence: [key: "user:42"]
      )

      # With message replay on a private channel
      {:ok, channel} = MyApp.Realtime.channel("private:room",
        broadcast: [replay: [since: 1_700_000_000, limit: 25]],
        private: true
      )
  """

  alias Supabase.Realtime
  alias Supabase.Realtime.Filter

  @typedoc """
  Channel structure for Supabase Realtime subscriptions.

  Fields:
  * `topic` - The channel topic string
  * `registry` - The channel registry process or module
  * `bindings` - Event bindings for this channel
  * `state` - Current state of the channel
  * `join_ref` - Reference for the join message
  * `leave_ref` - Reference of the in-flight phx_leave message
  * `timeout` - Timeout for operations in milliseconds
  * `params` - Additional parameters for the channel
  * `ref` - Unique reference for this channel
  * `pending_acks` - Map of pending acknowledgment references and their details
  """
  @type t :: %__MODULE__{
          topic: String.t(),
          registry: pid() | atom(),
          bindings: map(),
          state: Realtime.channel_state(),
          join_ref: Realtime.ref() | nil,
          leave_ref: Realtime.ref() | nil,
          timeout: pos_integer(),
          params: map(),
          ref: String.t(),
          pending_acks: map()
        }

  @enforce_keys [:topic, :registry]
  defstruct [
    :topic,
    :registry,
    :join_ref,
    :leave_ref,
    :ref,
    bindings: %{},
    state: :closed,
    timeout: 10_000,
    params: %{
      config: %{
        broadcast: %{ack: false, self: false},
        presence: %{key: ""},
        private: false
      }
    },
    pending_acks: %{}
  ]

  @doc """
  Creates a new channel struct.

  ## Parameters

  * `topic` - The topic to subscribe to
  * `registry` - The channel registry module or PID
  * `opts` - Additional options for the channel

  ## Options

  * `:timeout` - Timeout for operations in milliseconds (default: 10000)
  * `:params` - Additional parameters for the channel
  * `:ref` - Optional reference for the channel

  ## Returns

  * `%Channel{}` - A channel struct
  """
  @spec new(String.t(), pid() | atom(), keyword()) :: t()
  def new(topic, registry, opts \\ []) do
    topic = if String.starts_with?(topic, "realtime:"), do: topic, else: "realtime:#{topic}"

    params = opts[:params] || %{}
    config = Map.get(params, :config, %{})

    broadcast_opts = opts[:broadcast]
    presence_opts = opts[:presence]
    private? = opts[:private] || Map.get(config, :private, false)

    default_config = %{
      broadcast: %{ack: false, self: false},
      presence: %{key: ""},
      private: private?
    }

    merged_config =
      default_config
      |> Map.merge(config)
      |> Map.put(:private, private?)
      |> maybe_merge_broadcast(broadcast_opts)
      |> maybe_merge_presence(presence_opts)

    validate_replay!(merged_config)

    merged_params = Map.put(params, :config, merged_config)

    %__MODULE__{
      topic: topic,
      registry: registry,
      timeout: opts[:timeout] || 10_000,
      params: merged_params,
      ref: opts[:ref] || generate_ref()
    }
  end

  @doc """
  Parses and validates a binding filter for `type`.

  For `"postgres_changes"`: serializes a `%Supabase.Realtime.Filter{}`
  given as the `:filter` value into its wire string, validates the optional
  `:select` column list (a non-empty list of binaries; an empty list or any
  non-binary element is rejected), and keeps the rest of the filter as-is.

  For other types: keyword-to-map conversion and `event: :all`
  normalization (existing behavior).
  """
  @spec normalize_filter(String.t(), map() | keyword()) :: {:ok, map()} | {:error, :invalid_select}
  def normalize_filter(type, filter) when is_binary(type) do
    filter = if is_list(filter), do: Map.new(filter), else: filter
    filter = normalize_event_filter(filter)

    if type == "postgres_changes" do
      normalize_postgres_filter(filter)
    else
      {:ok, filter}
    end
  end

  @doc """
  Whether this channel was created with `private: true` (RLS-protected).
  """
  @spec private?(t()) :: boolean()
  def private?(%__MODULE__{params: %{config: %{private: private}}}), do: !!private
  def private?(_), do: false

  @doc """
  Updates the channel state.

  ## Parameters

  * `channel` - The channel struct
  * `state` - The new state

  ## Returns

  * `%Channel{}` - Updated channel struct
  """
  @spec update_state(t(), Realtime.channel_state()) :: t()
  def update_state(%__MODULE__{} = channel, state)
      when state in [:closed, :errored, :joined, :joining, :leaving, :timed_out] do
    %{channel | state: state}
  end

  @doc """
  Sets the join reference for the channel.

  ## Parameters

  * `channel` - The channel struct
  * `join_ref` - The join reference

  ## Returns

  * `%Channel{}` - Updated channel struct
  """
  @spec set_join_ref(t(), Realtime.ref()) :: t()
  def set_join_ref(%__MODULE__{} = channel, join_ref) when is_binary(join_ref) do
    %{channel | join_ref: join_ref}
  end

  @doc """
  Sets the leave reference for the channel.

  ## Parameters

  * `channel` - The channel struct
  * `leave_ref` - The leave reference

  ## Returns

  * `%Channel{}` - Updated channel struct
  """
  @spec set_leave_ref(t(), Realtime.ref()) :: t()
  def set_leave_ref(%__MODULE__{} = channel, leave_ref) when is_binary(leave_ref) do
    %{channel | leave_ref: leave_ref}
  end

  @doc """
  Adds a binding for an event type.

  ## Parameters

  * `channel` - The channel struct
  * `type` - The event type
  * `filter` - The event filter
  * `callback` - Optional callback function

  ## Returns

  * `%Channel{}` - Updated channel struct
  """
  @spec add_binding(t(), String.t(), Enumerable.t(), (map() -> any()) | nil) :: t()
  def add_binding(%__MODULE__{} = channel, type, filter, callback \\ nil) do
    filter = if is_list(filter), do: Map.new(filter), else: filter
    filter = normalize_event_filter(filter)

    binding = %{
      type: type,
      filter: filter,
      callback: callback,
      id: Map.get(filter, :id)
    }

    updated_bindings =
      Map.update(
        channel.bindings,
        type,
        [binding],
        &[binding | &1]
      )

    %{channel | bindings: updated_bindings}
  end

  @doc """
  Removes bindings for an event type.

  ## Parameters

  * `channel` - The channel struct
  * `type` - The event type
  * `filter` - The event filter

  ## Returns

  * `%Channel{}` - Updated channel struct
  """
  @spec remove_binding(t(), String.t(), map() | keyword()) :: t()
  def remove_binding(%__MODULE__{} = channel, type, filter) do
    filter = if is_list(filter), do: Map.new(filter), else: filter

    updated_bindings =
      Map.update(
        channel.bindings,
        type,
        [],
        &Enum.reject(&1, fn bind -> binding_match?(bind, filter) end)
      )

    %{channel | bindings: updated_bindings}
  end

  @doc """
  Whether two normalized `postgres_changes` filters are the same binding on
  the wire: the server collapses identical filters into a single subscription.

  Port of realtime-js `isSamePostgresFilter`. Both arguments must be
  `normalize_filter/2` output (a `%Filter{}` struct already built to a
  string, `select` already validated). `select` compares as
  `Enum.join(select, ",")` (order-sensitive, JS `join()` parity). Not
  compared: `id`, `callback`.
  """
  @spec same_postgres_filter?(map(), map()) :: boolean()
  def same_postgres_filter?(filter_a, filter_b) when is_map(filter_a) and is_map(filter_b) do
    filter_value(filter_a, :event) == filter_value(filter_b, :event) and
      filter_value(filter_a, :schema) == filter_value(filter_b, :schema) and
      filter_value(filter_a, :table) == filter_value(filter_b, :table) and
      filter_value(filter_a, :filter) == filter_value(filter_b, :filter) and
      select_key(filter_value(filter_a, :select)) == select_key(filter_value(filter_b, :select))
  end

  @doc """
  Checks if the channel is joined (subscribed).

  ## Parameters

  * `channel` - The channel struct

  ## Returns

  * `boolean` - True if joined, false otherwise
  """
  @spec joined?(t()) :: boolean()
  def joined?(%__MODULE__{state: :joined}), do: true
  def joined?(_), do: false

  @doc """
  Checks if the channel is in the process of joining.

  ## Parameters

  * `channel` - The channel struct

  ## Returns

  * `boolean` - True if joining, false otherwise
  """
  @spec joining?(t()) :: boolean()
  def joining?(%__MODULE__{state: :joining}), do: true
  def joining?(_), do: false

  @doc """
  Checks if the channel is in the process of leaving.

  ## Parameters

  * `channel` - The channel struct

  ## Returns

  * `boolean` - True if leaving, false otherwise
  """
  @spec leaving?(t()) :: boolean()
  def leaving?(%__MODULE__{state: :leaving}), do: true
  def leaving?(_), do: false

  @doc """
  Checks if the channel is closed.

  ## Parameters

  * `channel` - The channel struct

  ## Returns

  * `boolean` - True if closed, false otherwise
  """
  @spec closed?(t()) :: boolean()
  def closed?(%__MODULE__{state: :closed}), do: true
  def closed?(_), do: false

  @doc """
  Checks if the channel is in an error state.

  ## Parameters

  * `channel` - The channel struct

  ## Returns

  * `boolean` - True if errored, false otherwise
  """
  @spec errored?(t()) :: boolean()
  def errored?(%__MODULE__{state: :errored}), do: true
  def errored?(_), do: false

  @doc """
  Checks if a push can be sent on this channel.

  A push can be sent when the channel is joined and the client is connected.

  ## Parameters

  * `channel` - The channel struct

  ## Returns

  * `boolean` - True if a push can be sent, false otherwise
  """
  @spec can_push?(t()) :: boolean()
  def can_push?(%__MODULE__{state: :joined}), do: true
  def can_push?(_), do: false

  @doc """
  Adds a pending acknowledgment to the channel.

  Pure data only: the timeout timer is owned by the Connection, which passes
  its timer reference in.

  ## Parameters

  * `channel` - The channel struct
  * `ack_ref` - The acknowledgment reference
  * `caller` - The process that will receive the acknowledgment
  * `timer` - Timer reference owned by the Connection, or nil

  ## Returns

  * `%Channel{}` - Updated channel struct
  """
  @spec add_pending_ack(t(), String.t(), pid(), reference() | nil) :: t()
  def add_pending_ack(%__MODULE__{} = channel, ack_ref, caller, timer) do
    ack_info = %{caller: caller, timer: timer}

    %{channel | pending_acks: Map.put(channel.pending_acks, ack_ref, ack_info)}
  end

  @doc """
  Removes a pending acknowledgment from the channel.

  ## Parameters

  * `channel` - The channel struct
  * `ack_ref` - The acknowledgment reference

  ## Returns

  * `%Channel{}` - Updated channel struct
  """
  @spec remove_pending_ack(t(), String.t()) :: t()
  def remove_pending_ack(%__MODULE__{} = channel, ack_ref) do
    case Map.get(channel.pending_acks, ack_ref) do
      %{timer: timer} when timer != nil ->
        Process.cancel_timer(timer)
        %{channel | pending_acks: Map.delete(channel.pending_acks, ack_ref)}

      _ ->
        %{channel | pending_acks: Map.delete(channel.pending_acks, ack_ref)}
    end
  end

  @doc """
  Gets the caller process for a pending acknowledgment.

  ## Parameters

  * `channel` - The channel struct
  * `ack_ref` - The acknowledgment reference

  ## Returns

  * `{:ok, pid()}` - The caller process
  * `:error` - Acknowledgment not found
  """
  @spec get_ack_caller(t(), String.t()) :: {:ok, pid()} | :error
  def get_ack_caller(%__MODULE__{} = channel, ack_ref) do
    case Map.get(channel.pending_acks, ack_ref) do
      %{caller: caller} -> {:ok, caller}
      _ -> :error
    end
  end

  @doc """
  Checks if acknowledgments are enabled for this channel.

  ## Parameters

  * `channel` - The channel struct

  ## Returns

  * `boolean` - True if acknowledgments are enabled, false otherwise
  """
  @spec ack_enabled?(t()) :: boolean()
  def ack_enabled?(%__MODULE__{params: %{config: %{broadcast: %{ack: ack}}}}), do: ack
  def ack_enabled?(_), do: false

  # Private helper functions

  defp normalize_postgres_filter(%{filter: %Filter{} = f} = filter) do
    {:ok, %{filter | filter: Filter.build(f)}}
  end

  defp normalize_postgres_filter(filter) do
    case Map.get(filter, :select) do
      nil -> {:ok, filter}
      select -> if valid_select?(select), do: {:ok, filter}, else: {:error, :invalid_select}
    end
  end

  # A meaningful `select` is a non-empty list of column names. JS has no
  # runtime validation (its type says string[]); an empty array is never
  # meaningful on the wire, so it is rejected explicitly instead of being a
  # silent no-op.
  defp valid_select?(select) when is_list(select) and select != [] do
    Enum.all?(select, &is_binary/1)
  end

  defp valid_select?(_), do: false

  defp binding_match?(binding, filter) do
    filter_keys = Map.keys(filter)

    Enum.all?(filter_keys, fn key ->
      Map.get(binding.filter, key) == Map.get(filter, key)
    end)
  end

  defp normalize_event_filter(%{event: :all} = filter), do: %{filter | event: "*"}
  defp normalize_event_filter(filter), do: filter

  # atom-or-string key read: stored filters are atom-keyed (Map.new/1) but
  # callers may pass string-keyed maps through on/3
  defp filter_value(filter, key), do: Map.get(filter, key) || Map.get(filter, to_string(key))

  defp select_key(nil), do: nil
  defp select_key(select) when is_list(select), do: Enum.join(select, ",")

  defp maybe_merge_broadcast(config, nil), do: config

  defp maybe_merge_broadcast(config, opts) when is_list(opts) do
    {replay_opts, rest_opts} = Keyword.pop(opts, :replay)

    broadcast = Map.merge(config.broadcast, Map.new(rest_opts))

    broadcast =
      case replay_opts do
        nil -> broadcast
        replay when is_list(replay) -> Map.put(broadcast, :replay, build_replay(replay))
        replay when is_map(replay) -> Map.put(broadcast, :replay, replay)
      end

    %{config | broadcast: broadcast}
  end

  defp build_replay(opts) do
    since = Keyword.fetch!(opts, :since)

    replay = %{since: since}

    case Keyword.get(opts, :limit) do
      nil -> replay
      limit -> Map.put(replay, :limit, limit)
    end
  end

  defp validate_replay!(%{broadcast: %{replay: _replay}, private: false}) do
    raise ArgumentError,
          "broadcast replay requires a private channel. " <>
            "Set `private: true` when creating the channel."
  end

  defp validate_replay!(_config), do: :ok

  defp maybe_merge_presence(config, nil), do: config

  defp maybe_merge_presence(config, opts) when is_list(opts) do
    presence = Map.merge(config.presence, Map.new(opts))
    %{config | presence: presence}
  end

  defp generate_ref do
    "channel:" <> (16 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower))
  end
end
