defmodule Milvex do
  @external_resource "README.md"
  @moduledoc File.read!("README.md")

  alias Milvex.AnnSearch
  alias Milvex.Config
  alias Milvex.Connection
  alias Milvex.Data
  alias Milvex.Error
  alias Milvex.Errors.Invalid
  alias Milvex.ExprParams
  alias Milvex.Function
  alias Milvex.Index
  alias Milvex.QueryResult
  alias Milvex.Ranker.DecayRanker
  alias Milvex.Ranker.RRFRanker
  alias Milvex.Ranker.WeightedRanker
  alias Milvex.RPC
  alias Milvex.Schema
  alias Milvex.SearchResult

  alias Milvex.Milvus.Proto.Common.KeyValuePair

  alias Milvex.Milvus.Proto.Schema.CollectionSchema
  alias Milvex.Milvus.Proto.Schema.FieldSchema
  alias Milvex.Milvus.Proto.Schema.FunctionSchema
  alias Milvex.Milvus.Proto.Schema.FunctionScore
  alias Milvex.Milvus.Proto.Schema.IDs
  alias Milvex.Milvus.Proto.Schema.LongArray
  alias Milvex.Milvus.Proto.Schema.StringArray

  alias Milvex.Milvus.Proto.Milvus.AddCollectionFieldRequest
  alias Milvex.Milvus.Proto.Milvus.AddCollectionFunctionRequest
  alias Milvex.Milvus.Proto.Milvus.AlterCollectionFieldRequest
  alias Milvex.Milvus.Proto.Milvus.AlterCollectionFunctionRequest
  alias Milvex.Milvus.Proto.Milvus.AlterCollectionRequest
  alias Milvex.Milvus.Proto.Milvus.AlterCollectionSchemaRequest
  alias Milvex.Milvus.Proto.Milvus.AlterCollectionSchemaResponse
  alias Milvex.Milvus.Proto.Milvus.AlterIndexRequest
  alias Milvex.Milvus.Proto.Milvus.CreateCollectionRequest
  alias Milvex.Milvus.Proto.Milvus.CreateIndexRequest
  alias Milvex.Milvus.Proto.Milvus.CreatePartitionRequest
  alias Milvex.Milvus.Proto.Milvus.DeleteRequest
  alias Milvex.Milvus.Proto.Milvus.DescribeCollectionRequest
  alias Milvex.Milvus.Proto.Milvus.DescribeIndexRequest
  alias Milvex.Milvus.Proto.Milvus.DropCollectionFunctionRequest
  alias Milvex.Milvus.Proto.Milvus.DropCollectionRequest
  alias Milvex.Milvus.Proto.Milvus.DropIndexRequest
  alias Milvex.Milvus.Proto.Milvus.DropPartitionRequest
  alias Milvex.Milvus.Proto.Milvus.GetLoadStateRequest
  alias Milvex.Milvus.Proto.Milvus.GetVersionRequest
  alias Milvex.Milvus.Proto.Milvus.HasCollectionRequest
  alias Milvex.Milvus.Proto.Milvus.HasPartitionRequest
  alias Milvex.Milvus.Proto.Milvus.HybridSearchRequest
  alias Milvex.Milvus.Proto.Milvus.InsertRequest
  alias Milvex.Milvus.Proto.Milvus.LoadCollectionRequest
  alias Milvex.Milvus.Proto.Milvus.LoadPartitionsRequest
  alias Milvex.Milvus.Proto.Milvus.MilvusService
  alias Milvex.Milvus.Proto.Milvus.QueryRequest
  alias Milvex.Milvus.Proto.Milvus.ReleaseCollectionRequest
  alias Milvex.Milvus.Proto.Milvus.ReleasePartitionsRequest
  alias Milvex.Milvus.Proto.Milvus.SearchRequest
  alias Milvex.Milvus.Proto.Milvus.ShowCollectionsRequest
  alias Milvex.Milvus.Proto.Milvus.ShowPartitionsRequest
  alias Milvex.Milvus.Proto.Milvus.UpsertRequest

  alias Milvex.Milvus.Proto.Milvus.AlterCollectionSchemaRequest.Action,
    as: AlterCollectionSchemaAction

  alias Milvex.Milvus.Proto.Milvus.AlterCollectionSchemaRequest.AddRequest,
    as: AlterCollectionSchemaAddRequest

  alias Milvex.Milvus.Proto.Milvus.AlterCollectionSchemaRequest.DropRequest,
    as: AlterCollectionSchemaDropRequest

  alias Milvex.Milvus.Proto.Milvus.AlterCollectionSchemaRequest.FieldInfo,
    as: AlterCollectionSchemaFieldInfo

  @default_consistency_level :Bounded
  @default_shards_num 1
  @default_top_k 10
  @max_offset_plus_limit 16_384

  @typedoc """
  A collection identifier - either a string name or a module using `Milvex.Collection`.
  """
  @type collection_ref :: String.t() | module()

  @doc """
  Creates a new collection with the given schema.

  ## Parameters

    - `conn` - Connection process (pid or registered name)
    - `name` - Collection name
    - `schema` - The Schema struct defining the collection structure
    - `opts` - Options (see below)

  ## Options

    - `:db_name` - Database name (default: "")
    - `:shards_num` - Number of shards (default: 1)
    - `:consistency_level` - Consistency level (default: `:Bounded`)

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure

  ## Examples

      schema = Schema.build!(
        name: "movies",
        fields: [
          Field.primary_key("id", :int64, auto_id: true),
          Field.varchar("title", 512),
          Field.vector("embedding", 128)
        ]
      )

      :ok = Milvex.create_collection(conn, "movies", schema)
  """
  @spec create_collection(GenServer.server(), String.t(), Schema.t(), keyword()) ::
          :ok | {:error, Error.t()}
  def create_collection(conn, name, %Schema{} = schema, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts),
         {:ok, schema_bytes} <- encode_schema(schema) do
      request = %CreateCollectionRequest{
        db_name: get_db_name(opts),
        collection_name: name,
        schema: schema_bytes,
        shards_num: Keyword.get(opts, :shards_num, @default_shards_num),
        consistency_level: get_consistency_level(opts)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :create_collection,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "CreateCollection")
      end
    end
  end

  @doc """
  Drops (deletes) a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name or module using `Milvex.Collection`
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec drop_collection(GenServer.server(), collection_ref(), keyword()) ::
          :ok | {:error, Error.t()}
  def drop_collection(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %DropCollectionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :drop_collection,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "DropCollection")
      end
    end
  end

  @doc """
  Checks if a collection exists.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name or module using `Milvex.Collection`
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `{:ok, true}` if collection exists
    - `{:ok, false}` if collection does not exist
    - `{:error, error}` on failure
  """
  @spec has_collection(GenServer.server(), collection_ref(), keyword()) ::
          {:ok, boolean()} | {:error, Error.t()}
  def has_collection(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %HasCollectionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :has_collection,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "HasCollection") do
        {:ok, resp.value}
      end
    end
  end

  @doc """
  Describes a collection and returns its metadata.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name or module using `Milvex.Collection`
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `{:ok, info}` with collection info map containing:
      - `:schema` - The Schema struct
      - `:collection_id` - Collection ID
      - `:shards_num` - Number of shards
      - `:consistency_level` - Consistency level
      - `:created_timestamp` - Creation timestamp
      - `:aliases` - List of aliases
    - `{:error, error}` on failure
  """
  @spec describe_collection(GenServer.server(), collection_ref(), keyword()) ::
          {:ok, map()} | {:error, Error.t()}
  def describe_collection(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %DescribeCollectionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :describe_collection,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "DescribeCollection") do
        {:ok,
         %{
           schema: Schema.from_proto(resp.schema),
           collection_id: resp.collectionID,
           shards_num: resp.shards_num,
           consistency_level: resp.consistency_level,
           created_timestamp: resp.created_timestamp,
           aliases: resp.aliases
         }}
      end
    end
  end

  @doc """
  Lists all collections in the database.

  ## Parameters

    - `conn` - Connection process
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `{:ok, [names]}` - List of collection names
    - `{:error, error}` on failure
  """
  @spec list_collections(GenServer.server(), keyword()) ::
          {:ok, [String.t()]} | {:error, Error.t()}
  def list_collections(conn, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %ShowCollectionsRequest{
        db_name: get_db_name(opts)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :show_collections,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "ShowCollections") do
        {:ok, resp.collection_names}
      end
    end
  end

  @doc """
  Loads a collection into memory for querying.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name or module using `Milvex.Collection`
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:replica_number` - Number of replicas (default: 1)

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec load_collection(GenServer.server(), collection_ref(), keyword()) ::
          :ok | {:error, Error.t()}
  def load_collection(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %LoadCollectionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        replica_number: Keyword.get(opts, :replica_number, 1)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :load_collection,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "LoadCollection")
      end
    end
  end

  @doc """
  Releases a collection from memory.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name or module using `Milvex.Collection`
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec release_collection(GenServer.server(), collection_ref(), keyword()) ::
          :ok | {:error, Error.t()}
  def release_collection(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %ReleaseCollectionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :release_collection,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "ReleaseCollection")
      end
    end
  end

  @doc """
  Creates an index on a field in a collection.

  Can be called with either:
  - An `Index.t()` struct (recommended)
  - A field name string with options

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `index_or_field` - Either a `Milvex.Index.t()` struct or field name string
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:index_name` - Index name (default: "", only used with field name string)
    - `:index_type` - Index type (only used with field name string)
    - `:metric_type` - Distance metric (only used with field name string)
    - `:params` - Additional index parameters (only used with field name string)

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure

  ## Examples

      # Using Index struct (recommended)
      index = Index.hnsw("embedding", :cosine, m: 16, ef_construction: 256)
      :ok = Milvex.create_index(conn, "movies", index)

      # Using field name and options
      :ok = Milvex.create_index(conn, "movies", "embedding",
        index_type: "AUTOINDEX",
        metric_type: "COSINE"
      )
  """
  @spec create_index(GenServer.server(), collection_ref(), Index.t() | String.t(), keyword()) ::
          :ok | {:error, Error.t()}
  def create_index(conn, collection, index_or_field, opts \\ [])

  def create_index(conn, collection, %Index{} = index, opts) do
    with {:ok, _} <- Index.validate(index),
         {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %CreateIndexRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        field_name: index.field_name,
        index_name: index.name || "",
        extra_params: Index.to_extra_params(index)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :create_index,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "CreateIndex")
      end
    end
  end

  def create_index(conn, collection, field_name, opts) when is_binary(field_name) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      extra_params = build_index_params(opts)

      request = %CreateIndexRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        field_name: field_name,
        index_name: Keyword.get(opts, :index_name, ""),
        extra_params: extra_params
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :create_index,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "CreateIndex")
      end
    end
  end

  @doc """
  Drops an index from a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `field_name` - Field name of the indexed field
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:index_name` - Index name to drop (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure

  ## Examples

      :ok = Milvex.drop_index(conn, "movies", "embedding")
      :ok = Milvex.drop_index(conn, "movies", "embedding", index_name: "my_hnsw_index")
  """
  @spec drop_index(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          :ok | {:error, Error.t()}
  def drop_index(conn, collection, field_name, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %DropIndexRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        field_name: field_name,
        index_name: Keyword.get(opts, :index_name, "")
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :drop_index,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "DropIndex")
      end
    end
  end

  @doc """
  Describes an index on a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:field_name` - Field name (default: "")
    - `:index_name` - Index name (default: "")

  ## Returns

    - `{:ok, index_descriptions}` on success
    - `{:error, error}` on failure
  """
  @spec describe_index(GenServer.server(), collection_ref(), keyword()) ::
          {:ok, list()} | {:error, Error.t()}
  def describe_index(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %DescribeIndexRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        field_name: Keyword.get(opts, :field_name, ""),
        index_name: Keyword.get(opts, :index_name, "")
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :describe_index,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "DescribeIndex") do
        {:ok, resp.index_descriptions}
      end
    end
  end

  defp build_index_params(opts) do
    params = []

    params =
      if index_type = Keyword.get(opts, :index_type) do
        [%KeyValuePair{key: "index_type", value: index_type} | params]
      else
        params
      end

    params =
      if metric_type = Keyword.get(opts, :metric_type) do
        [%KeyValuePair{key: "metric_type", value: metric_type} | params]
      else
        params
      end

    params =
      if extra = Keyword.get(opts, :params) do
        encoded = Jason.encode!(extra)
        [%KeyValuePair{key: "params", value: encoded} | params]
      else
        params
      end

    params
  end

  @doc """
  Inserts data into a collection.

  Data can be provided as:
  - A list of row maps (auto-fetches schema from collection)
  - A `Milvex.Data` struct (pre-built data)

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `data` - Data to insert (list of maps or Data struct)
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:partition_name` - Partition to insert into (default: "")

  ## Returns

    - `{:ok, %{insert_count: count, ids: ids}}` on success
    - `{:error, error}` on failure

  ## Examples

      # Insert with auto-schema fetch
      {:ok, result} = Milvex.insert(conn, "movies", [
        %{title: "Movie 1", embedding: [0.1, 0.2, ...]},
        %{title: "Movie 2", embedding: [0.3, 0.4, ...]}
      ])

      # Insert with pre-built Data
      {:ok, data} = Data.from_rows(rows, schema)
      {:ok, result} = Milvex.insert(conn, "movies", data)
  """
  @spec insert(GenServer.server(), collection_ref(), Data.t() | [map() | struct()], keyword()) ::
          {:ok, %{insert_count: integer(), ids: list()}} | {:error, Error.t()}
  def insert(conn, collection, data, opts \\ []) do
    collection_name = resolve_collection_name(collection)

    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts),
         {:ok, prepared_data} <- ensure_data(data, collection_name, conn) do
      request = %InsertRequest{
        db_name: get_db_name(opts),
        collection_name: collection_name,
        partition_name: Keyword.get(opts, :partition_name, ""),
        fields_data: Data.to_proto(prepared_data),
        num_rows: Data.num_rows(prepared_data)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :insert,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "Insert") do
        {:ok,
         %{
           insert_count: resp.insert_cnt,
           ids: extract_ids(resp."IDs")
         }}
      end
    end
  end

  @doc """
  Deletes entities from a collection by filter expression.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `expr` - Filter expression (e.g., "id in [1, 2, 3]" or "age > 25")
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:partition_name` - Partition to delete from (default: "")
    - `:consistency_level` - Consistency level (default: `:Bounded`)
    - `:expr_params` - Template parameters map for the filter expression

  ## Returns

    - `{:ok, %{delete_count: count}}` on success
    - `{:error, error}` on failure

  ## Examples

      {:ok, result} = Milvex.delete(conn, "movies", "id in [1, 2, 3]")

      {:ok, result} = Milvex.delete(conn, "movies", "year < {cutoff}",
        expr_params: %{"cutoff" => 2000}
      )
  """
  @spec delete(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          {:ok, %{delete_count: integer()}} | {:error, Error.t()}
  def delete(conn, collection, expr, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %DeleteRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        partition_name: Keyword.get(opts, :partition_name, ""),
        expr: expr,
        consistency_level: get_consistency_level(opts),
        expr_template_values: ExprParams.to_proto(opts[:expr_params])
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :delete,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "Delete") do
        {:ok, %{delete_count: resp.delete_cnt}}
      end
    end
  end

  @doc """
  Upserts data into a collection.

  Works the same as `insert/4` but updates existing entities with matching primary keys.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `data` - Data to upsert (list of maps or Data struct)
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:partition_name` - Partition to upsert into (default: "")
    - `:partial_update` - When `true`, only the fields present in each row
      are updated and omitted fields keep their existing values. The primary
      key must be present in every row, and all rows must share the same
      key set. When `false` (default), omitted fields are overwritten to
      `null`, matching the original Milvus upsert semantics.

  ## Returns

    - `{:ok, %{upsert_count: count, ids: ids}}` on success
    - `{:error, error}` on failure
  """
  @spec upsert(GenServer.server(), collection_ref(), Data.t() | [map() | struct()], keyword()) ::
          {:ok, %{upsert_count: integer(), ids: list()}} | {:error, Error.t()}
  def upsert(conn, collection, data, opts \\ []) do
    collection_name = resolve_collection_name(collection)
    partial_update = Keyword.get(opts, :partial_update, false)

    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts),
         {:ok, prepared_data} <-
           ensure_data(data, collection_name, conn, partial_update: partial_update) do
      request = %UpsertRequest{
        db_name: get_db_name(opts),
        collection_name: collection_name,
        partition_name: Keyword.get(opts, :partition_name, ""),
        fields_data: Data.to_proto(prepared_data),
        num_rows: Data.num_rows(prepared_data),
        partial_update: partial_update
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :upsert,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "Upsert") do
        {:ok,
         %{
           upsert_count: resp.upsert_cnt,
           ids: extract_ids(resp."IDs")
         }}
      end
    end
  end

  @doc """
  Queries entities from a collection using a filter expression.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `expr` - Filter expression (e.g., "id > 100", "status == 'active'")
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:output_fields` - List of field names to return (default: all)
    - `:partition_names` - List of partitions to query (default: all)
    - `:limit` - Maximum number of results
    - `:offset` - Number of results to skip
    - `:order_by` - Order results by one or more scalar fields. Accepts a field
      name (`:price`), a list of fields (`[:price, :rating]`, all ascending), or
      an Ecto-style keyword list of directions (`[desc: :price, asc: :rating]`).
      Field names may be atoms or strings. Query-only — not supported by
      `search/4`, `hybrid_search/5`, `search_stream/4`, or `query_stream/4`.
    - `:consistency_level` - Consistency level (default: `:Bounded`)
    - `:expr_params` - Template parameters map for the filter expression

  ## Returns

    - `{:ok, QueryResult.t()}` on success
    - `{:error, error}` on failure

  ## Examples

      {:ok, result} = Milvex.query(conn, "movies", "year > 2020",
        output_fields: ["id", "title", "year"],
        limit: 100
      )

      {:ok, result} = Milvex.query(conn, "movies", "year > 2020",
        output_fields: ["id", "title", "rating"],
        order_by: [desc: :rating, asc: :title],
        limit: 100
      )

  ## Pagination

  `:offset + :limit` must be `<= 16384` (Milvus server-side hard cap). Over the
  cap returns `{:error, %Milvex.Errors.Invalid{}}`. For deeper walks across a
  collection, use `query_stream/4`, which advances by primary-key cursor and
  has no offset cap. See `guides/pagination_and_streaming.md`.
  """
  @spec query(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          {:ok, QueryResult.t()} | {:error, Error.t()}
  def query(conn, collection, expr, opts \\ []) do
    with :ok <- validate_offset_limit_cap(opts, :query),
         {:ok, order_param} <- Milvex.OrderBy.to_param(opts[:order_by]),
         {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %QueryRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        expr: expr,
        output_fields: Keyword.get(opts, :output_fields, []),
        partition_names: Keyword.get(opts, :partition_names, []),
        query_params: build_query_params(opts, order_param),
        consistency_level: get_consistency_level(opts),
        expr_template_values: ExprParams.to_proto(opts[:expr_params])
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :query,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "Query") do
        decode_result(resp, QueryResult)
      end
    end
  end

  @typedoc """
  Query vectors for search. Either a list of vectors (positional) or a map with atom keys (keyed).
  """
  @type vector_queries :: [[number()]] | %{atom() => [number()]}

  @doc """
  Searches for similar vectors in a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `vectors` - Query vectors: list of vectors or map with atom keys
    - `opts` - Options (`:vector_field` is required)

  ## Options

    - `:vector_field` - (required) Name of the vector field to search
    - `:top_k` - Number of results per query (default: 10)
    - `:output_fields` - List of field names to include in results
    - `:filter` - Filter expression string (e.g., "year > 2020")
    - `:metric_type` - Similarity metric (`:L2`, `:IP`, `:COSINE`)
    - `:search_params` - Map of search parameters (e.g., `%{"nprobe" => 10}`)
    - `:partition_names` - List of partition names to search
    - `:db_name` - Database name (default: "")
    - `:consistency_level` - Consistency level (default: `:Bounded`)
    - `:highlight` - A `Milvex.Highlighter.t()` to enable search result highlighting.
      Requires Milvus 2.6.8+; older servers return
      `{:error, %Milvex.Errors.Invalid{code: :server_version_unsupported}}`
    - `:expr_params` - Template parameters map for the filter expression
    - `:offset` - Number of results to skip for pagination (limit + offset <= 16384)
    - `:group_by_field` - Scalar field name to group results by
    - `:group_size` - Number of entities per group (default 1)
    - `:strict_group_size` - Boolean, enforce exact group_size per group
    - `:round_decimal` - Round scores to N decimal places (-1 to disable)
    - `:ignore_growing` - Boolean, skip growing segments during search

  ## Returns

    - `{:ok, SearchResult.t()}` on success
    - `{:error, error}` on failure

  ## Examples

      {:ok, result} = Milvex.search(conn, "movies", [[0.1, 0.2, 0.3, ...]],
        vector_field: "embedding",
        top_k: 10,
        output_fields: ["title", "year"]
      )

      {:ok, result} = Milvex.search(conn, "movies", [[0.1, 0.2, 0.3, ...]],
        vector_field: "embedding",
        filter: "year > {min_year} AND genre IN {genres}",
        expr_params: %{"min_year" => 2020, "genres" => ["action", "sci-fi"]}
      )

      # Multiple queries with filter
      {:ok, result} = Milvex.search(conn, "movies", [query1, query2],
        vector_field: "embedding",
        top_k: 5,
        filter: "year > 2020"
      )

      # Named queries - results keyed by same atoms
      {:ok, result} = Milvex.search(conn, "movies",
        %{matrix_like: embedding1, inception_like: embedding2},
        vector_field: "embedding",
        top_k: 5
      )
      result.hits[:matrix_like]     # => [%Hit{}, ...]
      result.hits[:inception_like]  # => [%Hit{}, ...]

  ## Pagination

  `:offset + :limit` (or `:offset + :top_k`) must be `<= 16384` (Milvus
  server-side hard cap). Over the cap returns `{:error, %Milvex.Errors.Invalid{}}`.
  For deeper paging on a single-vector search, use `search_stream/4`, which is
  backed by Milvus's iterator V2 protocol and has no offset cap.
  See `guides/pagination_and_streaming.md`.
  """
  @spec search(GenServer.server(), collection_ref(), vector_queries(), keyword()) ::
          {:ok, SearchResult.t()} | {:error, Error.t()}
  def search(conn, collection, vectors, opts \\ [])

  def search(conn, collection, vectors, opts) when is_map(vectors) and not is_struct(vectors) do
    keys = Map.keys(vectors)
    vectors_list = Enum.map(keys, &Map.get(vectors, &1))

    with {:ok, result} <- search(conn, collection, vectors_list, opts) do
      keyed_hits = Enum.zip(keys, result.hits) |> Map.new()
      {:ok, %{result | hits: keyed_hits}}
    end
  end

  def search(conn, collection, vectors, opts) when is_list(vectors) do
    collection_name = resolve_collection_name(collection)

    with :ok <- validate_offset_limit_cap(opts, :search),
         {:ok, vector_field} <- require_option(opts, :vector_field),
         {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts),
         :ok <- Milvex.Internal.require_highlight_support(conn, opts),
         {:ok, schema} <- resolve_schema(conn, collection, collection_name, opts),
         {:ok, field, is_nested} <- find_vector_field(schema, vector_field),
         {:ok, placeholder_bytes} <- build_ann_placeholder_group(vectors, field, is_nested) do
      request = %SearchRequest{
        db_name: get_db_name(opts),
        collection_name: collection_name,
        partition_names: Keyword.get(opts, :partition_names, []),
        dsl: Keyword.get(opts, :filter, ""),
        dsl_type: :BoolExprV1,
        search_input: {:placeholder_group, placeholder_bytes},
        output_fields: Keyword.get(opts, :output_fields, []),
        search_params: build_search_params(opts, vector_field),
        nq: length(vectors),
        consistency_level: get_consistency_level(opts),
        expr_template_values: ExprParams.to_proto(opts[:expr_params]),
        highlighter: build_highlighter(Keyword.get(opts, :highlight))
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :search,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "Search") do
        decode_result(resp, SearchResult)
      end
    end
  end

  @doc """
  Performs a hybrid search combining multiple ANN searches with reranking.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name or module
    - `searches` - List of `AnnSearch.t()` structs
    - `ranker` - `WeightedRanker.t()`, `RRFRanker.t()`, or `DecayRanker.t()`
    - `opts` - Options (see below)

  ## Options

    - `:output_fields` - List of field names to return
    - `:partition_names` - Partitions to search
    - `:consistency_level` - Consistency level (default: `:Bounded`)
    - `:db_name` - Database name (default: "")
    - `:limit` - Maximum number of final results
    - `:offset` - Number of results to skip for pagination
    - `:group_by_field` - Scalar field name to group results by
    - `:group_size` - Number of entities per group (default 1)
    - `:strict_group_size` - Boolean, enforce exact group_size per group
    - `:round_decimal` - Round scores to N decimal places (-1 to disable)
    - `:ignore_growing` - Boolean, skip growing segments during search

  ## Examples

      {:ok, search1} = AnnSearch.new("text_dense", [text_vec], limit: 10)
      {:ok, search2} = AnnSearch.new("image_dense", [image_vec], limit: 10)
      {:ok, ranker} = Ranker.weighted([0.7, 0.3])

      {:ok, results} = Milvex.hybrid_search(conn, "products", [search1, search2], ranker,
        output_fields: ["title", "price"]
      )

  ## Pagination

  `:offset + :limit` must be `<= 16384` (Milvus server-side hard cap). Over the
  cap returns `{:error, %Milvex.Errors.Invalid{}}`. There is no streaming
  iterator for hybrid search — Milvus's iterator protocol does not support
  sub-requests with reranking. For deeper pagination on hybrid queries,
  narrow the filter, batch the rerank yourself, or post-process results from
  multiple `search_stream/4` runs.
  """
  @spec hybrid_search(
          GenServer.server(),
          collection_ref(),
          [AnnSearch.t()],
          WeightedRanker.t() | RRFRanker.t() | DecayRanker.t(),
          keyword()
        ) :: {:ok, SearchResult.t()} | {:error, Error.t()}
  def hybrid_search(conn, collection, searches, ranker, opts \\ [])

  def hybrid_search(_conn, _collection, [], _ranker, _opts) do
    {:error, Invalid.exception(field: :searches, message: "must be a non-empty list")}
  end

  def hybrid_search(conn, collection, searches, %WeightedRanker{weights: weights} = ranker, opts) do
    if length(weights) != length(searches) do
      {:error, Invalid.exception(field: :weights, message: "count must match number of searches")}
    else
      do_hybrid_search(conn, collection, searches, ranker, opts)
    end
  end

  def hybrid_search(conn, collection, searches, %RRFRanker{} = ranker, opts) do
    do_hybrid_search(conn, collection, searches, ranker, opts)
  end

  def hybrid_search(conn, collection, searches, %DecayRanker{} = ranker, opts) do
    base_ranker = Keyword.get(opts, :base_ranker, %RRFRanker{})

    do_hybrid_search(conn, collection, searches, base_ranker, opts,
      function_score: build_function_score(ranker)
    )
  end

  @doc """
  Streams search results lazily using Milvus's native search-iterator V2 protocol.

  Each element of the returned `Stream.t()` is a single `Milvex.SearchResult.Hit`.
  Errors raise from inside the stream rather than being yielded as `{:error, _}` tuples,
  matching the convention of `File.stream!/1`, `IO.stream/2`, and `Postgrex` cursors.

  Iterator mode requires Milvus >= 2.4 and accepts only a **single** query vector.
  For multi-vector or named queries, use `search/4` with `:offset`/`:limit`.

  ## Examples

      Milvex.search_stream(conn, "movies", [0.1, 0.2, 0.3, 0.4],
        vector_field: "embedding",
        filter: "year > 2020",
        batch_size: 500
      )
      |> Stream.take(10_000)
      |> Enum.to_list()

  ## Options

  See module docs and the design spec for the full option matrix. Notable rejections:
  `:offset`, `:top_k`, `:group_by_field`, `:group_size`, `:strict_group_size` all raise
  `Milvex.Errors.Invalid` — these are server-iterator constraints, not implementation gaps.
  """
  @spec search_stream(GenServer.server(), collection_ref(), [number()], keyword()) ::
          Enumerable.t()
  def search_stream(conn, collection, vector, opts \\ []) do
    Milvex.Iterator.search_stream(conn, collection, vector, opts)
  end

  @doc """
  Streams query results lazily using Milvus's native query iterator (PK-walk).

  Each element of the returned `Stream.t()` is a single row map. Errors raise from
  inside the stream rather than being yielded as `{:error, _}` tuples, matching the
  convention of `File.stream!/1`, `IO.stream/2`, and `Postgrex` cursors.

  Use `query_stream/4` for full-collection scans or filter-walks beyond the
  `offset + limit <= 16384` cap on `query/4`.

  ## Examples

      Milvex.query_stream(conn, "movies", "year > 2000",
        output_fields: ["id", "title", "year"],
        batch_size: 1_000
      )
      |> Stream.filter(&(&1["year"] > 2010))
      |> Enum.count()

  ## Options

    - `:batch_size` - Rows fetched per RPC (default: 1_000, max: 16_384)
    - `:limit` - Total rows to emit before halting (default: unlimited)
    - `:output_fields` - List of field names to return
    - `:partition_names` - List of partitions to query
    - `:db_name` - Database name (default: "")
    - `:consistency_level` - Consistency level (default: `:Bounded`)
    - `:expr_params` - Template parameters map for the filter expression

  `:offset` is rejected — the iterator advances by primary-key cursor, not offset.
  """
  @spec query_stream(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          Enumerable.t()
  def query_stream(conn, collection, expr, opts \\ []) do
    Milvex.Iterator.query_stream(conn, collection, expr, opts)
  end

  defp do_hybrid_search(conn, collection, searches, ranker, opts, extra \\ []) do
    collection_name = resolve_collection_name(collection)

    with :ok <- validate_offset_limit_cap(opts, :hybrid),
         {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts),
         {:ok, schema} <- resolve_schema(conn, collection, collection_name, opts),
         {:ok, search_requests} <- build_search_requests(searches, schema) do
      request = %HybridSearchRequest{
        db_name: get_db_name(opts),
        collection_name: collection_name,
        requests: search_requests,
        rank_params: build_rank_params(ranker, opts),
        output_fields: Keyword.get(opts, :output_fields, []),
        partition_names: Keyword.get(opts, :partition_names, []),
        consistency_level: get_consistency_level(opts),
        function_score: Keyword.get(extra, :function_score)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :hybrid_search,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "HybridSearch") do
        decode_result(resp, SearchResult)
      end
    end
  end

  defp decode_result(response, result_module) do
    {:ok, result_module.from_proto(response)}
  rescue
    error in Invalid -> {:error, error}
  end

  defp build_search_requests(searches, schema) do
    results =
      Enum.map(searches, fn search ->
        ann_search_to_search_request(search, schema)
      end)

    case Enum.find(results, &match?({:error, _}, &1)) do
      nil -> {:ok, Enum.map(results, fn {:ok, req} -> req end)}
      error -> error
    end
  end

  defp ann_search_to_search_request(%AnnSearch{} = search, schema) do
    with {:ok, field, is_nested} <- find_vector_field(schema, search.anns_field),
         {:ok, placeholder_bytes} <- build_ann_placeholder_group(search.data, field, is_nested) do
      request = %SearchRequest{
        dsl: search.expr || "",
        dsl_type: :BoolExprV1,
        search_input: {:placeholder_group, placeholder_bytes},
        search_params: build_ann_search_params(search),
        nq: length(search.data),
        expr_template_values: ExprParams.to_proto(search.expr_params)
      }

      {:ok, request}
    end
  end

  defp build_ann_search_params(%AnnSearch{anns_field: field, limit: limit, params: params}) do
    base_params = [
      %KeyValuePair{key: "anns_field", value: field},
      %KeyValuePair{key: "topk", value: to_string(limit)}
    ]

    case params do
      nil ->
        [%KeyValuePair{key: "params", value: "{}"} | base_params]

      extra when is_map(extra) ->
        encoded = Jason.encode!(extra)
        [%KeyValuePair{key: "params", value: encoded} | base_params]
    end
  end

  defp build_rank_params(%WeightedRanker{weights: weights}, opts) do
    params = Jason.encode!(%{weights: weights})

    [
      %KeyValuePair{key: "strategy", value: "weighted"},
      %KeyValuePair{key: "params", value: params}
    ] ++ build_rank_pagination_params(opts)
  end

  defp build_rank_params(%RRFRanker{k: k}, opts) do
    params = Jason.encode!(%{k: k})

    [
      %KeyValuePair{key: "strategy", value: "rrf"},
      %KeyValuePair{key: "params", value: params}
    ] ++ build_rank_pagination_params(opts)
  end

  defp build_function_score(%DecayRanker{} = ranker) do
    params = [
      %KeyValuePair{key: "reranker", value: "decay"},
      %KeyValuePair{key: "function", value: Atom.to_string(ranker.function)},
      %KeyValuePair{key: "origin", value: to_string(ranker.origin)},
      %KeyValuePair{key: "scale", value: to_string(ranker.scale)},
      %KeyValuePair{key: "offset", value: to_string(ranker.offset)},
      %KeyValuePair{key: "decay", value: to_string(ranker.decay)}
    ]

    %FunctionScore{
      functions: [
        %FunctionSchema{
          name: "decay_ranker",
          type: :Rerank,
          input_field_names: [ranker.field],
          params: params
        }
      ]
    }
  end

  defp build_rank_pagination_params(opts) do
    []
    |> maybe_add_param("limit", opts[:limit])
    |> maybe_add_param("offset", opts[:offset])
    |> maybe_add_param("group_by_field", opts[:group_by_field])
    |> maybe_add_param("group_size", opts[:group_size])
    |> maybe_add_param("strict_group_size", opts[:strict_group_size])
    |> maybe_add_param("round_decimal", opts[:round_decimal])
    |> maybe_add_param("ignore_growing", opts[:ignore_growing])
  end

  defp build_highlighter(highlight), do: Milvex.Internal.build_highlighter(highlight)

  # ============================================================================
  # Partition Operations
  # ============================================================================

  @doc """
  Creates a partition in a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `partition_name` - Name for the new partition
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure

  ## Examples

      :ok = Milvex.create_partition(conn, "movies", "movies_2024")
  """
  @spec create_partition(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          :ok | {:error, Error.t()}
  def create_partition(conn, collection, partition_name, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %CreatePartitionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        partition_name: partition_name
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :create_partition,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "CreatePartition")
      end
    end
  end

  @doc """
  Drops a partition from a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `partition_name` - Name of the partition to drop
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure

  ## Examples

      :ok = Milvex.drop_partition(conn, "movies", "movies_2024")
  """
  @spec drop_partition(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          :ok | {:error, Error.t()}
  def drop_partition(conn, collection, partition_name, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %DropPartitionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        partition_name: partition_name
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :drop_partition,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "DropPartition")
      end
    end
  end

  @doc """
  Checks if a partition exists in a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `partition_name` - Partition name to check
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `{:ok, true}` if partition exists
    - `{:ok, false}` if partition does not exist
    - `{:error, error}` on failure

  ## Examples

      {:ok, true} = Milvex.has_partition(conn, "movies", "movies_2024")
  """
  @spec has_partition(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          {:ok, boolean()} | {:error, Error.t()}
  def has_partition(conn, collection, partition_name, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %HasPartitionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        partition_name: partition_name
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :has_partition,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "HasPartition") do
        {:ok, resp.value}
      end
    end
  end

  @doc """
  Lists all partitions in a collection.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `{:ok, partition_names}` - List of partition names
    - `{:error, error}` on failure

  ## Examples

      {:ok, ["_default", "movies_2024"]} = Milvex.list_partitions(conn, "movies")
  """
  @spec list_partitions(GenServer.server(), collection_ref(), keyword()) ::
          {:ok, [String.t()]} | {:error, Error.t()}
  def list_partitions(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %ShowPartitionsRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :show_partitions,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "ShowPartitions") do
        {:ok, resp.partition_names}
      end
    end
  end

  @doc """
  Loads partitions into memory for querying.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `partition_names` - List of partition names to load
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")
    - `:replica_number` - Number of replicas (default: 1)

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure

  ## Examples

      :ok = Milvex.load_partitions(conn, "movies", ["movies_2024", "movies_2023"])
  """
  @spec load_partitions(GenServer.server(), collection_ref(), [String.t()], keyword()) ::
          :ok | {:error, Error.t()}
  def load_partitions(conn, collection, partition_names, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %LoadPartitionsRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        partition_names: partition_names,
        replica_number: Keyword.get(opts, :replica_number, 1)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :load_partitions,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "LoadPartitions")
      end
    end
  end

  @doc """
  Releases partitions from memory.

  ## Parameters

    - `conn` - Connection process
    - `collection` - Collection name
    - `partition_names` - List of partition names to release
    - `opts` - Options

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure

  ## Examples

      :ok = Milvex.release_partitions(conn, "movies", ["movies_2024"])
  """
  @spec release_partitions(GenServer.server(), collection_ref(), [String.t()], keyword()) ::
          :ok | {:error, Error.t()}
  def release_partitions(conn, collection, partition_names, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %ReleasePartitionsRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        partition_names: partition_names
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :release_partitions,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "ReleasePartitions")
      end
    end
  end

  @doc """
  Returns the raw Milvus server version string, without caching or config overrides.

  See `server_version/2` for the parsed, cached, override-aware version.

  ## Returns

    - `{:ok, "2.6.1"}` on success
    - `{:error, error}` on failure
  """
  @spec get_version(GenServer.server(), keyword()) ::
          {:ok, String.t()} | {:error, Error.t()}
  def get_version(conn, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :get_version,
               %GetVersionRequest{},
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "GetVersion") do
        {:ok, resp.version}
      end
    end
  end

  @doc """
  Returns the parsed Milvus server version.

  Uses the connection's `:server_version` override when configured; otherwise returns
  the version the connection detected when it established the current channel. No RPC
  is sent, and `opts` only carries the `:timeout` for reaching the connection process.
  When detection failed or the version could not be parsed, returns an error with code
  `:server_version_unknown` until the connection reconnects.

  See `get_version/2` for the raw server response.

  ## Returns

    - `{:ok, %Version{}}` on success
    - `{:error, error}` on failure
  """
  @spec server_version(GenServer.server(), keyword()) ::
          {:ok, Version.t()} | {:error, Error.t()}
  def server_version(conn, opts \\ []), do: Milvex.ServerVersion.get(conn, opts)

  @doc """
  Returns the load state of a collection.

  ## Options

    - `:db_name` - Database name (default: "")
    - `:partition_names` - List of partition names to scope the check

  ## Returns

    - `{:ok, :not_loaded | :loading | :loaded | :not_exist}` on success
    - `{:error, error}` on failure
  """
  @spec get_load_state(GenServer.server(), collection_ref(), keyword()) ::
          {:ok, :not_loaded | :loading | :loaded | :not_exist}
          | {:error, Error.t()}
  def get_load_state(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %GetLoadStateRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        partition_names: Keyword.get(opts, :partition_names, [])
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :get_load_state,
               request,
               rpc_opts
             ),
           {:ok, resp} <- RPC.with_status_check(response, "GetLoadState") do
        {:ok, normalize_load_state(resp.state)}
      end
    end
  end

  @doc """
  Alters collection-level KV properties. Supports setting and deleting keys.

  ## Options

    - `:set` - Keyword list of properties to set (e.g. `[ttl_seconds: 3600]`)
    - `:delete` - List of property keys to remove
    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec alter_collection(GenServer.server(), collection_ref(), keyword()) ::
          :ok | {:error, Error.t()}
  def alter_collection(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %AlterCollectionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        properties: build_kv_pairs(Keyword.get(opts, :set, [])),
        delete_keys: Enum.map(Keyword.get(opts, :delete, []), &to_string/1)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :alter_collection,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "AlterCollection")
      end
    end
  end

  @doc """
  Alters per-field KV properties (max_length widening, mmap, default value, etc).

  Only KV-level field properties are alterable. Type/dimension/PK changes are
  not supported by Milvus and must be handled by drop+recreate.

  ## Options

    - `:set` - Keyword list of properties to set
    - `:delete` - List of property keys to remove
    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec alter_collection_field(
          GenServer.server(),
          collection_ref(),
          String.t(),
          keyword()
        ) :: :ok | {:error, Error.t()}
  def alter_collection_field(conn, collection, field_name, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %AlterCollectionFieldRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        field_name: field_name,
        properties: build_kv_pairs(Keyword.get(opts, :set, [])),
        delete_keys: Enum.map(Keyword.get(opts, :delete, []), &to_string/1)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :alter_collection_field,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "AlterCollectionField")
      end
    end
  end

  @doc """
  Adds a single field to an existing collection (Milvus < 3.0 path).

  Milvus 3.0+ can use `alter_collection_schema/3` for batch
  add/drop. The field MUST be nullable or have a default; PK and vector
  fields cannot be added this way.

  ## Options

    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec add_collection_field(
          GenServer.server(),
          collection_ref(),
          Schema.Field.t(),
          keyword()
        ) :: :ok | {:error, Error.t()}
  def add_collection_field(conn, collection, %Schema.Field{} = field, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts),
         {:ok, schema_bytes} <- encode_field_schema(field) do
      request = %AddCollectionFieldRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        schema: schema_bytes
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :add_collection_field,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "AddCollectionField")
      end
    end
  end

  @doc """
  Atomically adds and/or drops fields on a collection (Milvus 3.0+).

  Older servers do not implement this RPC and return
  `{:error, %Milvex.Errors.Grpc{code: 12}}`.

  Either `:add_fields` (with optional `:add_functions`) or `:drop_fields`
  may be supplied — the request carries a oneof `action`, so a single call
  performs either an add or a drop. The Milvus DropRequest can only target
  one field per call, so `:drop_fields` accepts at most one name; pass
  multiple by issuing multiple calls (the planner/runner is responsible for
  sequencing them).

  Function drops are not supported here — use `drop_collection_function/4`.

  ## Options

    - `:add_fields` - List of `Milvex.Schema.Field.t()` to add
    - `:add_functions` - List of `Milvex.Function.t()` to add alongside fields
    - `:drop_fields` - List with exactly one field name (string) to drop
    - `:do_physical_backfill` - If true, physically backfill new fields
      (default: false, logical add)
    - `:db_name` - Database name (default: "")

  The response's `alter_status` must be successful for this call to return `:ok`.

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec alter_collection_schema(GenServer.server(), collection_ref(), keyword()) ::
          :ok | {:error, Error.t()}
  def alter_collection_schema(conn, collection, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts),
         {:ok, action} <- build_schema_action(opts) do
      request = %AlterCollectionSchemaRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        action: action
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :alter_collection_schema,
               request,
               rpc_opts
             ) do
        check_alter_collection_schema_status(response)
      end
    end
  end

  @doc """
  Alters runtime KV properties of an index (mmap, etc).

  Structural params (`index_type`, `metric_type`, `M`, `nlist`, ...) are NOT
  alterable via this call — drop and recreate the index instead.

  ## Options

    - `:set` - Keyword list of properties to set
    - `:delete` - List of property keys to remove
    - `:db_name` - Database name (default: "")

  ## Returns

    - `:ok` on success
    - `{:error, error}` on failure
  """
  @spec alter_index(GenServer.server(), collection_ref(), String.t(), keyword()) ::
          :ok | {:error, Error.t()}
  def alter_index(conn, collection, index_name, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %AlterIndexRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        index_name: index_name,
        extra_params: build_kv_pairs(Keyword.get(opts, :set, [])),
        delete_keys: Enum.map(Keyword.get(opts, :delete, []), &to_string/1)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :alter_index,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "AlterIndex")
      end
    end
  end

  @doc """
  Adds a function (BM25, embedding, ...) to an existing collection.

  ## Options

    - `:db_name` - Database name (default: "")
  """
  @spec add_collection_function(
          GenServer.server(),
          collection_ref(),
          Function.t(),
          keyword()
        ) :: :ok | {:error, Error.t()}
  def add_collection_function(conn, collection, %Function{} = function, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %AddCollectionFunctionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        functionSchema: Function.to_proto(function)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :add_collection_function,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "AddCollectionFunction")
      end
    end
  end

  @doc """
  Alters parameters of an existing collection function.

  The function name in the supplied `Milvex.Function` is used as the target
  to alter; the rest of the function fields are sent as the new schema.

  ## Options

    - `:db_name` - Database name (default: "")
  """
  @spec alter_collection_function(
          GenServer.server(),
          collection_ref(),
          Function.t(),
          keyword()
        ) :: :ok | {:error, Error.t()}
  def alter_collection_function(conn, collection, %Function{} = function, opts \\ []) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %AlterCollectionFunctionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        function_name: function.name,
        functionSchema: Function.to_proto(function)
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :alter_collection_function,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "AlterCollectionFunction")
      end
    end
  end

  @doc """
  Drops a function from a collection by name.

  ## Options

    - `:db_name` - Database name (default: "")
  """
  @spec drop_collection_function(
          GenServer.server(),
          collection_ref(),
          String.t(),
          keyword()
        ) :: :ok | {:error, Error.t()}
  def drop_collection_function(conn, collection, function_name, opts \\ [])
      when is_binary(function_name) do
    with {:ok, channel_fn, rpc_opts} <- resolve_channel(conn, opts) do
      request = %DropCollectionFunctionRequest{
        db_name: get_db_name(opts),
        collection_name: resolve_collection_name(collection),
        function_name: function_name
      }

      with {:ok, response} <-
             RPC.call(
               channel_fn,
               MilvusService.Stub,
               :drop_collection_function,
               request,
               rpc_opts
             ) do
        RPC.check_status(response, "DropCollectionFunction")
      end
    end
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  defp resolve_channel(conn, opts) do
    # Fetch config without picking a channel: on pooled connections a
    # channel pick consumes a round-robin slot, and fetching one just for
    # config would skew the rotation. The channel itself is picked fresh
    # by `channel_fn` on each RPC attempt.
    case Connection.get_config(conn, opts) do
      {:ok, config} ->
        channel_fn = fn -> Connection.get_channel(conn, opts) end
        {:ok, channel_fn, Config.merge_rpc_opts(config, opts)}

      {:error, _} = error ->
        error
    end
  end

  defp resolve_collection_name(name), do: Milvex.Internal.resolve_collection_name(name)

  defp resolve_schema(conn, collection, collection_name, opts) do
    Milvex.Internal.resolve_schema(
      conn,
      collection,
      collection_name,
      opts,
      &describe_collection/3
    )
  end

  defp get_db_name(opts), do: Keyword.get(opts, :db_name, "")

  defp get_consistency_level(opts) do
    Keyword.get(opts, :consistency_level, @default_consistency_level)
  end

  defp encode_schema(schema) do
    schema_proto = Schema.to_proto(schema)
    {:ok, CollectionSchema.encode(schema_proto)}
  rescue
    e in Invalid -> {:error, e}
    e -> {:error, Invalid.exception(field: :schema, message: "Failed to encode: #{inspect(e)}")}
  end

  defp ensure_data(data, collection, conn, opts \\ [])

  defp ensure_data(%Data{} = data, _collection, _conn, _opts), do: {:ok, data}

  defp ensure_data(rows, collection, conn, opts) when is_list(rows) do
    case detect_row_type(rows) do
      {:collection_struct, module} ->
        schema = Milvex.Collection.to_schema(module)
        maps = Enum.map(rows, &struct_to_map/1)
        Data.from_rows(maps, schema, opts)

      :map ->
        with {:ok, info} <- describe_collection(conn, collection) do
          Data.from_rows(rows, info.schema, opts)
        end
    end
  end

  defp detect_row_type([]), do: :map

  defp detect_row_type([%{__struct__: module} | _]) when is_atom(module) do
    if function_exported?(module, :__collection__, 0) do
      {:collection_struct, module}
    else
      :map
    end
  end

  defp detect_row_type(_), do: :map

  defp struct_to_map(%{__struct__: _} = struct), do: Map.from_struct(struct)

  defp extract_ids(nil), do: []
  defp extract_ids(%IDs{id_field: {:int_id, %LongArray{data: ids}}}), do: ids
  defp extract_ids(%IDs{id_field: {:str_id, %StringArray{data: ids}}}), do: ids
  defp extract_ids(_), do: []

  defp build_query_params(opts, order_param) do
    []
    |> maybe_add_param("limit", opts[:limit])
    |> maybe_add_param("offset", opts[:offset])
    |> maybe_prepend_param(order_param)
  end

  defp maybe_prepend_param(params, nil), do: params
  defp maybe_prepend_param(params, %KeyValuePair{} = param), do: [param | params]

  defp maybe_add_param(params, _key, nil), do: params

  defp maybe_add_param(params, key, value) do
    [%KeyValuePair{key: key, value: to_string(value)} | params]
  end

  defp require_option(opts, key) do
    case Keyword.fetch(opts, key) do
      {:ok, value} ->
        {:ok, value}

      :error ->
        {:error, Invalid.exception(field: key, message: "#{key} is required")}
    end
  end

  @spec validate_offset_limit_cap(keyword(), :search | :query | :hybrid) ::
          :ok | {:error, Milvex.Error.t()}
  defp validate_offset_limit_cap(opts, mode) do
    offset = Keyword.get(opts, :offset, 0)
    limit = effective_limit(opts, mode)

    cond do
      not is_integer(offset) or offset < 0 ->
        :ok

      not is_integer(limit) or limit < 0 ->
        :ok

      offset + limit > @max_offset_plus_limit ->
        {:error,
         Invalid.exception(
           field: :offset,
           message: format_cap_message(offset, limit, mode)
         )}

      true ->
        :ok
    end
  end

  defp effective_limit(opts, :search) do
    case Keyword.fetch(opts, :limit) do
      {:ok, limit} -> limit
      :error -> Keyword.get(opts, :top_k, 0)
    end
  end

  defp effective_limit(opts, _other), do: Keyword.get(opts, :limit, 0)

  defp format_cap_message(offset, limit, mode) do
    "offset + limit must be <= #{@max_offset_plus_limit} " <>
      "(got: offset=#{offset}, limit=#{limit}); " <>
      cap_suggestion(mode)
  end

  defp cap_suggestion(:search), do: "use Milvex.search_stream/4 for deeper paging"
  defp cap_suggestion(:query), do: "use Milvex.query_stream/4 for deeper paging"

  defp cap_suggestion(:hybrid),
    do:
      "hybrid_search has no iterator; narrow the query with stricter filters or batch the rerank yourself"

  defp find_vector_field(schema, field_name) do
    Milvex.Internal.find_vector_field(schema, field_name)
  end

  defp build_ann_placeholder_group(data, field, is_nested) do
    Milvex.Internal.build_ann_placeholder_group(data, field, is_nested)
  end

  defp build_search_params(opts, vector_field) do
    params = [%KeyValuePair{key: "anns_field", value: vector_field}]

    params =
      case Keyword.get(opts, :top_k, @default_top_k) do
        nil -> params
        top_k -> [%KeyValuePair{key: "topk", value: to_string(top_k)} | params]
      end

    params =
      case Keyword.get(opts, :metric_type) do
        nil -> params
        metric -> [%KeyValuePair{key: "metric_type", value: to_string(metric)} | params]
      end

    params =
      case Keyword.get(opts, :search_params) do
        nil ->
          [%KeyValuePair{key: "params", value: "{}"} | params]

        extra when is_map(extra) ->
          encoded = Jason.encode!(extra)
          [%KeyValuePair{key: "params", value: encoded} | params]
      end

    params
    |> maybe_add_param("offset", opts[:offset])
    |> maybe_add_param("group_by_field", opts[:group_by_field])
    |> maybe_add_param("group_size", opts[:group_size])
    |> maybe_add_param("strict_group_size", opts[:strict_group_size])
    |> maybe_add_param("round_decimal", opts[:round_decimal])
    |> maybe_add_param("ignore_growing", opts[:ignore_growing])
  end

  defp normalize_load_state(:LoadStateNotExist), do: :not_exist
  defp normalize_load_state(:LoadStateNotLoad), do: :not_loaded
  defp normalize_load_state(:LoadStateLoading), do: :loading
  defp normalize_load_state(:LoadStateLoaded), do: :loaded

  defp build_kv_pairs(properties) do
    Enum.map(properties, fn {k, v} ->
      %KeyValuePair{key: to_string(k), value: to_string(v)}
    end)
  end

  defp physical_field_schema(%Schema.Field{is_dynamic: true}) do
    raise Invalid,
      field: :is_dynamic,
      message: "dynamic keys belong in $meta, not physical columns"
  end

  defp physical_field_schema(field), do: Schema.Field.to_proto(field)

  defp encode_field_schema(%Schema.Field{} = field) do
    proto = physical_field_schema(field)
    {:ok, FieldSchema.encode(proto)}
  rescue
    e in Invalid ->
      {:error, e}

    e in [Protobuf.EncodeError] ->
      {:error, Invalid.exception(field: :schema, message: Exception.message(e))}
  end

  defp build_schema_action(opts) do
    cond do
      Keyword.get(opts, :drop_functions, []) != [] ->
        {:error,
         Invalid.exception(
           field: :drop_functions,
           message:
             "alter_collection_schema does not support dropping functions; " <>
               "use Milvex.drop_collection_function/4"
         )}

      has_adds?(opts) ->
        {:ok, wrap_action({:add_request, build_add_request(opts)})}

      has_drops?(opts) ->
        build_drop_action(opts)

      true ->
        {:error,
         Invalid.exception(
           field: :action,
           message:
             "alter_collection_schema requires :add_fields, :add_functions, " <>
               "or :drop_fields"
         )}
    end
  rescue
    e in Invalid -> {:error, e}
  end

  defp has_adds?(opts) do
    Keyword.get(opts, :add_fields, []) != [] or
      Keyword.get(opts, :add_functions, []) != []
  end

  defp has_drops?(opts) do
    Keyword.get(opts, :drop_fields, []) != []
  end

  defp build_add_request(opts) do
    field_infos =
      opts
      |> Keyword.get(:add_fields, [])
      |> Enum.map(fn %Schema.Field{} = field ->
        %AlterCollectionSchemaFieldInfo{field_schema: physical_field_schema(field)}
      end)

    func_schemas =
      opts
      |> Keyword.get(:add_functions, [])
      |> Enum.map(fn %Function{} = function -> Function.to_proto(function) end)

    %AlterCollectionSchemaAddRequest{
      field_infos: field_infos,
      func_schema: func_schemas,
      do_physical_backfill: Keyword.get(opts, :do_physical_backfill, false)
    }
  end

  defp build_drop_action(opts) do
    case Keyword.get(opts, :drop_fields, []) do
      [name] when is_binary(name) ->
        request = %AlterCollectionSchemaDropRequest{identifier: {:field_name, name}}
        {:ok, wrap_action({:drop_request, request})}

      names when is_list(names) and length(names) > 1 ->
        {:error,
         Invalid.exception(
           field: :drop_fields,
           message: "AlterCollectionSchema drops at most one field per call; issue multiple calls"
         )}

      _ ->
        {:error,
         Invalid.exception(
           field: :drop_fields,
           message: "drop_fields must be a list with exactly one field name (string)"
         )}
    end
  end

  defp wrap_action(op_tuple) do
    %AlterCollectionSchemaAction{op: op_tuple}
  end

  defp check_alter_collection_schema_status(%AlterCollectionSchemaResponse{
         alter_status: alter_status
       }) do
    RPC.check_status(alter_status, "AlterCollectionSchema")
  end
end
