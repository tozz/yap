defmodule Yap.Builds.Revision do
  use Ecto.Schema
  @primary_key false
  schema "build_revisions" do
    belongs_to :build, Yap.Builds.Build, type: :binary_id, primary_key: true
    field :sequence, :integer, primary_key: true
    field :plan, :map
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
