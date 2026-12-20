defmodule Supabase.Realtime do
  @moduledoc """
  Client for Supabase Realtime.

  This module provides a behavior for building Realtime clients that connect
  to Supabase Realtime. It supports database change subscriptions, broadcast
  messages, and presence tracking.

  ## Core Architecture

  The client has three main components:

  1. **Connection** - WebSocket management, heartbeats, reconnection with
     stepped backoff, send/push buffers, and HTTP fallback for broadcasts.
  2. **Channel Registry** - Routes messages to handlers, tracks channel states,
     supports wildcard event matching.
  3. **Channel Store** - ETS-based storage for channel data.

  ## Installation

  Add `supabase_realtime` to your dependencies in `mix.exs`:

      def deps do
        [
          {:supabase_realtime, "~> 0.4.0"}
        ]
      end

  ## Quick Start

  First, create a Supabase client with `Supabase.init_client/3`:

      {:ok, client} = Supabase.init_client(
        "https://your-project.supabase.co",
        "your-api-key"
      )

  Then define a module that uses `Supabase.Realtime`:

      defmodule MyApp.Realtime do
        use Supabase.Realtime

        def start_link(opts \\\\ []) do
          Supabase.Realtime.start_link(__MODULE__, opts)
        end

        @impl true
        def handle_event({:postgres_changes, :insert, payload}) do
          IO.inspect(payload, label: "New record")
          :ok
        end

        @impl true
        def handle_event({:broadcast, event_name, payload}) do
          IO.inspect(payload, label: "Broadcast")
          :ok
        end

        @impl true
        def handle_event({:presence, event, payload}) do
          IO.inspect(payload, label: "Presence")
          :ok
        end
      end

  Add it to your supervision tree:

      {:ok, client} = Supabase.init_client(
        System.fetch_env!("SUPABASE_URL"),
        System.fetch_env!("SUPABASE_KEY")
      )

      children = [
        {MyApp.Realtime, client: client}
      ]

  ## Subscribing to Database Changes

      {:ok, channel} = MyApp.Realtime.channel("public:users")

      # Listen to INSERT events on the users table
      :ok = MyApp.Realtime.on(channel, "postgres_changes",
        event: :insert,
        schema: "public",
        table: "users"
      )

      # Listen to all events on the users table
      :ok = MyApp.Realtime.on(channel, "postgres_changes",
        event: :all,
        schema: "public",
        table: "users"
      )

      # Listen with a filter
      :ok = MyApp.Realtime.on(channel, "postgres_changes",
        event: :update,
        schema: "public",
        table: "users",
        filter: "id=eq.1"
      )

  ## Broadcast Messages

      :ok = MyApp.Realtime.broadcast(channel, "new_message", %{text: "Hello!"})

  ## Wildcard Events

  Use `event: :all` or `event: "*"` to listen to all broadcast events
  on a channel:

      :ok = MyApp.Realtime.on(channel, "broadcast", event: "*")

  ## Unsubscribe

      :ok = MyApp.Realtime.unsubscribe(channel)
      :ok = MyApp.Realtime.remove_all_channels()

  ## Options

  These options can be passed to `start_link/2`:

  * `:client` (required) - A `%Supabase.Client{}` struct from `Supabase.init_client/3`.
  * `:name` - Process registration name.
  * `:timeout` - Connection timeout in milliseconds (default: 10000).
  * `:heartbeat_interval` - Milliseconds between heartbeats (default: 25000).
  * `:reconnect_after_ms` - A function that receives the attempt count and returns
    a delay in milliseconds. Defaults to stepped backoff (1s, 2s, 5s, 10s).
  * `:rejoin_after_ms` - A function that receives the try count and returns the
    per-channel rejoin delay in milliseconds. Defaults to stepped backoff
    (1s, 2s, 5s, then 10s).
  * `:http_fallback` - When `true`, broadcast messages are sent over HTTP
    if the WebSocket connection is down (default: false).
  * `:access_token_fn` - A zero-arity function or `{mod, fun, args}` tuple
    that returns `{:ok, token}` or `{:error, reason}`. Used to refresh tokens
    before each connection attempt.
  * `:tls_opts` - Keyword list merged over the default TLS options, for hosts
    without an OS trust store or with a private CA.
  * `:params` - A map of extra query params appended to the WebSocket URL.
  * `:vsn` - Realtime protocol version negotiated in the WebSocket query
    string. "1.0.0" (default) sends JSON objects in text frames; "2.0.0" opts
    into JSON arrays plus binary framing for user broadcasts. The negotiated
    vsn always wins over any `vsn` key inside `:params`.
  * `:serializer` - A module implementing the
    `Supabase.Realtime.Serializer` behaviour. Overrides the serializer derived
    from `:vsn`; you own matching it to the wire format the server negotiates
    for the given vsn. Satisfies realtime-js style custom encode/decode hooks.
  * `:serializer_opts` - Keyword list forwarded to every serializer
    encode/decode call. `Serializer.V2` reads `:allowed_metadata_keys`.

  ### Example with all options

      {:ok, _pid} = MyApp.Realtime.start_link(
        client: client,
        heartbeat_interval: :timer.seconds(15),
        reconnect_after_ms: fn tries -> min(:timer.seconds(10), :timer.seconds(tries)) end,
        http_fallback: true,
        access_token_fn: fn -> MyApp.Auth.get_token() end,
        params: %{log_level: "debug"}
      )

  ## Event Handling

  The `handle_event/1` callback receives events matching your subscriptions.
  It must return `:ok`.

  Event shapes:

  * Database changes: `{:postgres_changes, operation, payload}`
  * Broadcast messages: `{:broadcast, event_name, payload}`
  * Presence updates: `{:presence, event, payload}`
  """

  alias Supabase.Realtime
  alias Supabase.Realtime.Channel
  alias Supabase.Realtime.Message

  @typedoc """
  Connection states for the WebSocket client.

  * `:connecting` - Attempting to establish connection
  * `:open` - Connection is established and operational
  * `:closing` - Connection is in the process of closing
  * `:closed` - Connection is closed
  """
  @type connection_state :: :connecting | :open | :closing | :closed

  @typedoc """
  Channel states for subscriptions.

  * `:closed` - Channel is not subscribed
  * `:errored` - Channel encountered an error during subscription
  * `:joined` - Channel is successfully subscribed
  * `:joining` - Channel is in the process of subscribing
  * `:leaving` - Channel is in the process of unsubscribing
  * `:timed_out` - A join or leave push timed out
  """
  @type channel_state :: :closed | :errored | :joined | :joining | :leaving | :timed_out

  @typedoc """
  Subscription states for channels.

  * `:subscribed` - Successfully subscribed to events
  * `:timed_out` - Subscription attempt timed out
  * `:closed` - Subscription has been closed
  * `:channel_error` - Error occurred during subscription
  """
  @type subscribe_state :: :subscribed | :timed_out | :closed | :channel_error

  @typedoc """
  Types of events that can be received from the server.

  * `:broadcast` - User-generated broadcast messages
  * `:presence` - Presence state updates
  * `:postgres_changes` - Database change events
  * `:system` - System events like heartbeats
  """
  @type realtime_listen_type :: :broadcast | :presence | :postgres_changes | :system

  @type client :: Supabase.Client.t()
  @type t :: pid() | atom()
  @type channel :: Channel.t()
  @type event_type :: :postgres_changes | :broadcast | :presence
  @type event_filter :: Enumerable.t()
  @type channel_opts :: keyword()
  @type start_option ::
          {:name, atom()}
          | {:client, Supabase.Client.t()}
          | {:timeout, pos_integer()}
          | {:rejoin_after_ms, (pos_integer() -> pos_integer())}
  @typedoc """
  Types of PostgreSQL database changes.

  * `:all` - All event types (represented as `*` in filters)
  * `:insert` - Record insertion
  * `:update` - Record update
  * `:delete` - Record deletion
  """
  @type postgres_changes_event_type :: :all | :insert | :update | :delete
  @typedoc """
  Filter for PostgreSQL database changes.

  The `:filter` value is either the wire string (PostgREST syntax) or a
  `Supabase.Realtime.Filter` struct, which `on/3` serializes automatically.
  The optional `:select` list restricts the columns the server sends back in
  the change payload's `record`.
  """
  @type postgres_changes_filter :: %{
          required(:event) => postgres_changes_event_type() | String.t(),
          required(:schema) => String.t(),
          optional(:table) => String.t(),
          optional(:filter) => String.t() | Supabase.Realtime.Filter.t(),
          optional(:select) => [String.t()]
        }
  @type postgres_change_event ::
          {:postgres_changes, postgres_changes_event_type(), postgres_changes_filter()}
  @type broadcast_event ::
          {:broadcast, String.t(), map()}
  @typedoc """
  Types of presence events.

  * `:join` - User has joined
  * `:leave` - User has left
  * `:sync` - Presence state synchronization
  """
  @type presence_event ::
          {:presence, :join | :leave | :sync, map()}

  @typedoc """
  Represents a channel subscription event.
  """
  @type event :: postgres_change_event() | broadcast_event() | presence_event()

  @typedoc """
  Message reference type used for tracking message delivery.
  """
  @type ref :: String.t()

  @typedoc """
  Acknowledgment reference type used for tracking broadcast acknowledgments.
  """
  @type ack_ref :: String.t()

  @typedoc """
  Acknowledgment response types.
  """
  @type ack_response :: {:ok, :acknowledged} | {:error, :timeout} | {:error, :not_supported}

  @typedoc """
  Realtime message payload structure.
  """
  @type realtime_message :: %{
          topic: String.t(),
          event: String.t(),
          payload: map(),
          ref: ref(),
          join_ref: ref() | nil
        }

  @typedoc """
  Configuration options for realtime connection.
  """
  @type config_options :: %{
          optional(:broadcast) => %{
            optional(:self) => boolean(),
            optional(:ack) => boolean()
          },
          optional(:presence) => %{
            optional(:key) => String.t()
          },
          optional(:postgres_changes) => list(postgres_changes_filter()),
          optional(:private) => boolean()
        }

  @typedoc """
  Error response for various operations.
  """
  @type error_response ::
          {:error, :subscription_error, String.t()}
          | {:error, :connection_error, String.t()}
          | {:error, :invalid_channel, String.t()}
          | {:error, :timeout, String.t()}
          | {:error, atom(), String.t()}

  @doc """
  Callback invoked when a realtime event is received.

  This callback is called whenever an event matching the subscribed patterns
  is received from the server.

  ## Parameters

  * `event` - The event data structured based on its type:
    * `{:postgres_changes, operation, payload}` - Database change events
    * `{:broadcast, event_name, payload}` - Broadcast messages
    * `{:presence, presence_event, payload}` - Presence updates
  """
  @callback handle_event(event()) :: :ok

  defmacro __using__(_opts) do
    quote do
      @behaviour Supabase.Realtime

      use Supervisor

      unquote(generate_supervisor_init())
      unquote(generate_api_functions())
    end
  end

  @doc """
  Starts a Realtime client process linked to the current process.

  ## Options

  * `:client` (required) - A `%Supabase.Client{}` struct from `Supabase.init_client/3`.
  * `:name` - Registers the process with the given name.
  * `:timeout` - Connection timeout in milliseconds (default: 10000).
  * `:heartbeat_interval` - Milliseconds between heartbeats (default: 25000).
  * `:reconnect_after_ms` - Function that receives attempt count and returns delay in ms.
  * `:rejoin_after_ms` - Function that receives the try count and returns the
    per-channel rejoin delay in ms (default: stepped 1s, 2s, 5s, 10s).
  * `:http_fallback` - Send broadcasts over HTTP when WebSocket is down (default: false).
  * `:access_token_fn` - Zero-arity function returning `{:ok, token}` for token refresh.
  * `:tls_opts` - Keyword list merged over the default TLS options.
  * `:params` - Map of extra query params for the WebSocket URL.
  * `:vsn` - Realtime protocol version ("1.0.0" default | "2.0.0"); overrides
    any `vsn` key inside `:params` in the query string.
  * `:serializer` - Module implementing the `Supabase.Realtime.Serializer`
    behaviour; overrides the vsn-derived serializer.
  * `:serializer_opts` - Keyword list forwarded to every serializer call.
  """
  @spec start_link(module(), [start_option()]) :: Supervisor.on_start()
  def start_link(module, opts \\ []) do
    Supervisor.start_link(module, opts, name: module)
  end

  @doc """
  Creates a new channel for subscription.

  ## Parameters

  * `client` - The client module or PID
  * `topic` - The topic to subscribe to
  * `opts` - Channel options

  ## Returns

  * `{:ok, channel}` - A channel struct
  """
  @spec channel(client() | t(), String.t(), channel_opts()) :: {:ok, channel()} | {:error, term()}
  def channel(client, topic, opts \\ []) do
    with pid when is_pid(pid) <- ensure_pid(client) do
      Channel.Registry.create_channel(pid, topic, opts)
    end
  end

  @doc """
  Subscribes to events on a channel with an event filter.

  ## Parameters

  * `channel` - The channel struct returned by `channel/3`
  * `type` - The event type (e.g., "postgres_changes", "broadcast", "presence")
  * `filter` - Filter options like event type, schema, table, etc.

  ## Examples

      Realtime.on(channel, "postgres_changes", event: :insert, schema: "public", table: "users")
      Realtime.on(channel, "broadcast", event: "new_message")
      Realtime.on(channel, "presence", event: "join")

      # With a typed filter builder and a column `select` list
      alias Supabase.Realtime.Filter

      Realtime.on(channel, "postgres_changes",
        event: :update,
        schema: "public",
        table: "users",
        filter: Filter.new() |> Filter.eq("id", 1) |> Filter.lt("age", 30),
        select: ["id", "first_name"]
      )

  ## Returns

  * `:ok` - The binding was stored
  * `{:error, :channel_not_found}` - The channel is not registered
  * `{:error, :already_joining}` - A `postgres_changes` or `presence` binding
    was added while the channel is joining (these bindings are part of the
    join payload, so they cannot be added after the join started)
  * `{:error, :already_joined}` - Same, while the channel is joined. Broadcast
    bindings are allowed at any time.
  * `{:error, :invalid_select}` - A `postgres_changes` `select:` was given
    that is not a non-empty list of column names
  * `{:error, :duplicate_binding}` - A `postgres_changes` binding identical
    (event, schema, table, filter, select) to one already on this channel.
    The server collapses identical filters into a single subscription, so a
    duplicate would desync the client's positional binding ids.
  """
  @spec on(channel(), String.t(), event_filter()) :: :ok | {:error, term()}
  def on(%Channel{} = channel, type, filter) when is_binary(type) and (is_list(filter) or is_map(filter)) do
    with pid when is_pid(pid) <- ensure_pid(channel.registry) do
      Channel.Registry.subscribe(pid, channel, type, filter)
    end
  end

  @doc """
  Sends a message on a channel.

  ## Parameters

  * `conn` - The connection PID or name
  * `channel` - The channel struct
  * `payload` - The message payload

  ## Examples

      # raw path: the payload's `:event` and `:payload` keys become the
      # wire `event` and `payload` fields
      Realtime.send(conn, channel, %{event: "custom_event", payload: %{body: "Hello"}})

      # for broadcasts use broadcast/4, which wraps the payload in the
      # %{type: "broadcast", event: ..., payload: ...} envelope the
      # server expects
      Realtime.broadcast(conn, channel, "new_message", %{body: "Hello"})
  """
  @spec send(pid | module, channel(), map()) :: :ok | {:error, term()}
  def send(conn, %Channel{} = channel, payload) when is_map(payload) do
    with pid when is_pid(pid) <- ensure_pid(conn) do
      Realtime.Connection.send_message(pid, channel, payload)
    end
  end

  @doc """
  Tracks presence state on a channel.

  This function sends a presence tracking message that allows other
  connected clients to see this client's state through presence events.

  ## Parameters

  * `conn` - The connection PID or name
  * `channel` - The channel struct
  * `presence_state` - Map of presence state to track

  ## Examples

      Realtime.track(conn, channel, %{user_id: 123, online_at: DateTime.utc_now()})

  ## Returns

  * `:ok` - Successfully sent track message
  * `{:error, term()}` - Failed to send track message
  """
  @spec track(pid | module, channel(), map()) :: :ok | {:error, term()}
  def track(conn, %Channel{} = channel, presence_state) when is_map(presence_state) do
    with pid when is_pid(pid) <- ensure_pid(conn) do
      message = Message.presence_track_message(channel, presence_state)
      Realtime.Connection.send_message(pid, channel, message)
    end
  end

  @doc """
  Untracks presence on a channel.

  This function sends a presence untracking message that removes this client's
  state from the shared presence state visible to other clients.

  ## Parameters

  * `conn` - The connection PID or name
  * `channel` - The channel struct

  ## Examples

      Realtime.untrack(conn, channel)

  ## Returns

  * `:ok` - Successfully sent untrack message
  * `{:error, term()}` - Failed to send untrack message
  """
  @spec untrack(pid | module, channel()) :: :ok | {:error, term()}
  def untrack(conn, %Channel{} = channel) do
    with pid when is_pid(pid) <- ensure_pid(conn) do
      message = Message.presence_untrack_message(channel)
      Realtime.Connection.send_message(pid, channel, message)
    end
  end

  @doc """
  Unsubscribes from a channel.

  ## Parameters

  * `channel` - The channel to unsubscribe from
  """
  @spec unsubscribe(channel()) :: :ok | {:error, term()}
  def unsubscribe(%Channel{} = channel) do
    with pid when is_pid(pid) <- ensure_pid(channel.registry) do
      Channel.Registry.unsubscribe(pid, channel)
    end
  end

  @doc """
  Updates the access token for all connections.

  This function allows refreshing the authentication token used with the Realtime
  connection without disconnecting. The token is persisted on the connection
  state and applied on the next join/rejoin payload, so it returns `:ok` even
  when disconnected. Joined channels get an immediate `access_token` push
  while the WebSocket is open.

  ## Parameters

  * `conn` - The connection PID or name
  * `token` - The new access token

  ## Returns

  * `:ok` - The token was persisted
  * `{:error, term()}` - Failed to resolve the connection
  """
  @spec set_auth(pid() | module(), String.t()) :: :ok | {:error, term()}
  def set_auth(conn, token) when is_binary(token) do
    with pid when is_pid(pid) <- ensure_pid(conn) do
      Realtime.Connection.set_auth(pid, token)
    end
  end

  @doc """
  Updates the access token for a specific channel.

  This function allows refreshing the authentication token used with the Realtime
  connection for a specific channel without disconnecting.

  ## Parameters

  * `conn` - The connection PID or name
  * `channel` - The channel struct
  * `token` - The new access token

  ## Returns

  * `:ok` - Successfully sent the token update
  * `{:error, term()}` - Failed to send the token update
  """
  @spec set_auth(pid() | module(), channel(), String.t()) :: :ok | {:error, term()}
  def set_auth(conn, %Channel{} = channel, token) when is_binary(token) do
    with pid when is_pid(pid) <- ensure_pid(conn) do
      message = Message.access_token_message(channel, token)
      Realtime.Connection.send_message(pid, channel, message)
    end
  end

  @doc """
  Sends a broadcast message to a channel.

  This is a helper function that simplifies sending broadcast messages by
  constructing the appropriate payload format.

  ## Parameters

  * `conn` - The connection PID or name
  * `channel` - The channel struct
  * `event` - The event name
  * `payload` - The message payload

  ## Returns

  * `:ok` - Successfully sent the broadcast
  * `{:error, term()}` - Failed to send the broadcast
  """
  @spec broadcast(pid() | module(), channel(), String.t(), map()) :: :ok | {:error, term()}
  def broadcast(conn, %Channel{} = channel, event, payload) when is_binary(event) and is_map(payload) do
    with pid when is_pid(pid) <- ensure_pid(conn) do
      message = Message.broadcast_message(channel, event, payload)
      Realtime.Connection.send_message(pid, channel, message)
    end
  end

  @doc """
  Sends a broadcast message to a channel with acknowledgment support.

  This function sends a broadcast message and optionally returns an acknowledgment
  reference if acknowledgments are enabled on the channel.

  ## Parameters

  * `conn` - The connection PID or name
  * `channel` - The channel struct
  * `event` - The event name
  * `payload` - The message payload

  ## Returns

  * `{:ok, ack_ref}` - Successfully sent with acknowledgment enabled
  * `:ok` - Successfully sent without acknowledgment
  * `{:error, term()}` - Failed to send the broadcast
  """
  @spec broadcast_with_ack(pid() | module(), channel(), String.t(), map()) ::
          {:ok, ack_ref()} | :ok | {:error, term()}
  def broadcast_with_ack(conn, %Channel{} = channel, event, payload) when is_binary(event) and is_map(payload) do
    with pid when is_pid(pid) <- ensure_pid(conn) do
      do_broadcast_with_ack(pid, channel, event, payload)
    end
  end

  defp do_broadcast_with_ack(pid, channel, event, payload) do
    if Channel.ack_enabled?(channel) do
      ack_ref = generate_ack_ref()
      message = Message.broadcast_message_with_ack(channel, event, payload, ack_ref)

      with :ok <- Realtime.Connection.send_message_with_ack(pid, channel, message, ack_ref), do: {:ok, ack_ref}
    else
      message = Message.broadcast_message(channel, event, payload)
      Realtime.Connection.send_message(pid, channel, message)
    end
  end

  @doc """
  Wait for an acknowledgment for a broadcast message.

  This function blocks the calling process until an acknowledgment is received
  or a timeout occurs.

  ## Parameters

  * `ack_ref` - The acknowledgment reference
  * `opts` - Options including `:timeout` (default: 5000ms)

  ## Returns

  * `{:ok, :acknowledged}` - Message was acknowledged
  * `{:error, :timeout}` - No acknowledgment received within timeout
  * `{:error, :not_found}` - Acknowledgment reference not found
  """
  @spec wait_for_ack(ack_ref(), keyword()) :: ack_response()
  def wait_for_ack(ack_ref, opts \\ []) when is_binary(ack_ref) do
    timeout = Keyword.get(opts, :timeout, 5000)

    receive do
      {:ack_received, ^ack_ref} ->
        {:ok, :acknowledged}

      {:ack_timeout, ^ack_ref} ->
        {:error, :timeout}
    after
      timeout ->
        {:error, :timeout}
    end
  end

  @doc """
  Lists all active channel subscriptions.

  ## Parameters

  * `registry` - The channel registry module or PID

  ## Returns

  * A list of `%Channel{}` structs
  """
  @spec list_channels(client() | t()) :: [channel()] | {:error, term()}
  def list_channels(registry) do
    with pid when is_pid(pid) <- ensure_pid(registry) do
      Channel.Registry.list_channels(pid)
    end
  end

  @doc """
  Removes all channel subscriptions.

  ## Parameters

  * `registry` - The channel registry module or PID
  """
  @spec remove_all_channels(client() | t()) :: :ok | {:error, term()}
  def remove_all_channels(registry) do
    with pid when is_pid(pid) <- ensure_pid(registry) do
      Channel.Registry.remove_all_channels(pid)
    end
  end

  @doc """
  Gets the connection status.

  ## Parameters

  * `client` - The client module or PID
  """
  @spec connection_state(client() | t()) :: connection_state()
  def connection_state(client) do
    with pid when is_pid(pid) <- ensure_pid(client) do
      Realtime.Connection.state(pid)
    end
  end

  @doc """
  Fetches the channel registry for a client.

  ## Parameters

  * `realtime` - The client module or PID
  """
  def fetch_channel_registry(realtime) do
    registry_name = Module.concat(realtime, Registry)

    if pid = Process.whereis(registry_name) do
      {:ok, pid}
    else
      {:error, :registry_not_found}
    end
  end

  @doc """
  Fetches the connection PID for a client.

  ## Parameters

  * `realtime` - The client module or PID
  """
  def fetch_connection(realtime) do
    conn_name = Module.concat(realtime, Connection)

    if pid = Process.whereis(conn_name) do
      {:ok, pid}
    else
      {:error, :connection_not_found}
    end
  end

  # Helper functions for macro generation

  defp generate_supervisor_init do
    quote do
      @impl Supervisor
      def init(opts) do
        module = opts[:name] || __MODULE__
        client = Keyword.fetch!(opts, :client)
        heartbeat_interval = opts[:heartbeat_interval] || to_timeout(second: 25)
        store_name = Module.concat(module, Store)
        registry_name = Module.concat(module, Registry)
        conn_name = Module.concat(module, Connection)
        reconnect_after_ms = opts[:reconnect_after_ms]
        rejoin_after_ms = opts[:rejoin_after_ms]
        http_fallback = opts[:http_fallback] || false
        access_token_fn = opts[:access_token_fn]
        tls_opts = opts[:tls_opts]
        custom_params = opts[:params] || %{}

        children =
          [
            {Channel.Store, name: store_name},
            {Channel.Registry,
             module: module,
             name: registry_name,
             store: store_name,
             connection: conn_name,
             rejoin_after_ms: rejoin_after_ms},
            {Realtime.Connection,
             name: conn_name,
             registry: registry_name,
             store: store_name,
             client: client,
             heartbeat_interval: heartbeat_interval,
             reconnect_after_ms: reconnect_after_ms,
             http_fallback: http_fallback,
             access_token_fn: access_token_fn,
             tls_opts: tls_opts,
             vsn: opts[:vsn],
             serializer: opts[:serializer],
             serializer_opts: opts[:serializer_opts],
             params: custom_params}
          ]

        Supervisor.init(children, strategy: :one_for_one)
      end
    end
  end

  defp generate_api_functions do
    quote do
      unquote(generate_basic_api_functions())
      unquote(generate_presence_functions())
      unquote(generate_auth_and_broadcast_functions())
    end
  end

  defp generate_basic_api_functions do
    quote do
      @doc """
      Check `Supabase.Realtime.channel/3` for more information.
      """
      def channel(topic, opts \\ []) do
        with {:ok, registry} <- Realtime.fetch_channel_registry(__MODULE__) do
          Realtime.channel(registry, topic, opts)
        end
      end

      @doc """
      Check `Supabase.Realtime.list_channels/1` for more information.
      """
      def list_channels do
        with {:ok, registry} <- Realtime.fetch_channel_registry(__MODULE__) do
          Realtime.list_channels(registry)
        end
      end

      @doc """
      Check `Supabase.Realtime.remove_all_channels/1` for more information.
      """
      def remove_all_channels do
        with {:ok, registry} <- Realtime.fetch_channel_registry(__MODULE__) do
          Realtime.remove_all_channels(registry)
        end
      end

      @doc """
      Check `Supabase.Realtime.connection_state/1` for more information.
      """
      def connection_state do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.connection_state(conn)
        end
      end

      @doc """
      Check `Supabase.Realtime.on/3` for more information.
      """
      defdelegate on(channel, type, filter), to: Realtime

      @doc """
      Check `Supabase.Realtime.send/3` for more information.
      """
      def send(channel, payload) do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.send(conn, channel, payload)
        end
      end

      @doc """
      Check `Supabase.Realtime.unsubscribe/1` for more information.
      """
      defdelegate unsubscribe(channel), to: Realtime
    end
  end

  defp generate_presence_functions do
    quote do
      @doc """
      Track presence state on a channel.

      Allows tracking the current client's state so other clients can see it.
      """
      def track(channel, presence_state) do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.track(conn, channel, presence_state)
        end
      end

      @doc """
      Untrack presence state on a channel.

      Removes the current client's state from the channel presence.
      """
      def untrack(channel) do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.untrack(conn, channel)
        end
      end

      @doc """
      Get the current presence state for a channel.

      Returns a map of presence information from all clients.
      """
      def presence_state do
        with {:ok, registry} <- Realtime.fetch_channel_registry(__MODULE__) do
          GenServer.call(registry, :get_presence_state)
        end
      end
    end
  end

  defp generate_auth_and_broadcast_functions do
    quote do
      @doc """
      Update the authentication token used for all channels.
      """
      def set_auth(token) when is_binary(token) do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.set_auth(conn, token)
        end
      end

      @doc """
      Update the authentication token for a specific channel.
      """
      def set_auth(channel, token) when is_binary(token) do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.set_auth(conn, channel, token)
        end
      end

      @doc """
      Send a broadcast message to a channel.
      """
      def broadcast(channel, event, payload) do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.broadcast(conn, channel, event, payload)
        end
      end

      @doc """
      Send a broadcast message to a channel with acknowledgment support.

      If acknowledgments are enabled on the channel, returns an acknowledgment reference
      that can be used with `wait_for_ack/2` to wait for delivery confirmation.

      ## Parameters

      * `channel` - The channel struct
      * `event` - The event name
      * `payload` - The message payload

      ## Returns

      * `{:ok, ack_ref}` - When acknowledgments are enabled
      * `:ok` - When acknowledgments are disabled
      * `{:error, term()}` - When an error occurs
      """
      def broadcast_with_ack(channel, event, payload) do
        with {:ok, conn} <- Realtime.fetch_connection(__MODULE__) do
          Realtime.broadcast_with_ack(conn, channel, event, payload)
        end
      end

      @doc """
      Wait for an acknowledgment for a broadcast message.

      ## Parameters

      * `ack_ref` - The acknowledgment reference returned by `broadcast_with_ack/3`
      * `opts` - Options including `:timeout` (default: 5000ms)

      ## Returns

      * `{:ok, :acknowledged}` - Message was acknowledged
      * `{:error, :timeout}` - No acknowledgment received within timeout
      * `{:error, :not_supported}` - Channel doesn't support acknowledgments
      """
      def wait_for_ack(ack_ref, opts \\ []) do
        Realtime.wait_for_ack(ack_ref, opts)
      end
    end
  end

  # Helper function to ensure we have a PID
  defp ensure_pid(client) when is_pid(client), do: client
  defp ensure_pid(client) when is_atom(client), do: Process.whereis(client)
  defp ensure_pid(_), do: {:error, :invalid_client}

  # Helper function to generate acknowledgment references
  defp generate_ack_ref do
    "ack:" <> (16 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower))
  end
end
