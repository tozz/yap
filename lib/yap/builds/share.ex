defmodule Yap.Builds.Share do
  @moduledoc "An immutable snapshot without the source build or account identifiers."
  use Ecto.Schema

  @primary_key {:token, :string, autogenerate: false}
  schema "build_shares" do
    field :fingerprint, :binary
    field :revision, :string
    field :sequence, :integer
    field :plan, :map
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
