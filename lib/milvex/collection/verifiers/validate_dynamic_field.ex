defmodule Milvex.Collection.Verifiers.ValidateDynamicField do
  @moduledoc """
  Verifies that dynamic fields are only used with valid scalar types.

  Dynamic fields are only supported for scalar types: bool, int8, int16, int32,
  int64, float, double, varchar, text, and json. They cannot be used with vectors,
  arrays, or structs.
  """

  use Spark.Dsl.Verifier

  @valid_dynamic_types [
    :bool,
    :int8,
    :int16,
    :int32,
    :int64,
    :float,
    :double,
    :varchar,
    :text,
    :json
  ]

  @impl true
  def verify(dsl_state) do
    fields = Spark.Dsl.Extension.get_entities(dsl_state, [:collection, :fields])
    module = Spark.Dsl.Verifier.get_persisted(dsl_state, :module)

    dynamic = Enum.filter(fields, & &1.dynamic)
    enabled = Spark.Dsl.Extension.get_opt(dsl_state, [:collection], :enable_dynamic_field, false)

    if dynamic != [] and not enabled do
      {:error,
       Spark.Error.DslError.exception(
         message: "Dynamic fields require enable_dynamic_field true",
         path: [:collection, :enable_dynamic_field],
         module: module
       )}
    else
      case Enum.flat_map(dynamic, &validate_dynamic_field(&1, module)) do
        [] -> :ok
        [first | _] -> {:error, first}
      end
    end
  end

  defp validate_dynamic_field(%{type: type, name: name}, module)
       when type not in @valid_dynamic_types do
    [
      Spark.Error.DslError.exception(
        message:
          "Dynamic fields are only supported for scalar types (#{Enum.join(@valid_dynamic_types, ", ")}), not #{type}",
        path: [:collection, :fields, name],
        module: module
      )
    ]
  end

  defp validate_dynamic_field(_field, _module), do: []
end
