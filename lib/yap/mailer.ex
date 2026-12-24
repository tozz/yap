defmodule Yap.Mailer do
  use Swoosh.Mailer, otp_app: :yap

  def adapter, do: Application.fetch_env!(:yap, __MODULE__)[:adapter]

  def enabled?, do: not is_nil(adapter())
end
