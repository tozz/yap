defmodule Yap.WebP do
  @moduledoc "Read tree, gem and gear image dimensions before publishing a WebP."
  import Bitwise, only: [band: 2, bsl: 2, bsr: 2]

  # Read dimensions without decoding pixels. RIFF pads odd chunk sizes.
  # VP8 and VP8L store 14 bits per axis. VP8L and VP8X store dimensions minus one.
  def size!(image, opts \\ [])

  def size!(<<"RIFF", size::little-32, "WEBP", chunks::binary>>, opts) when size == byte_size(chunks) + 4,
    do: image_size!(chunks, nil, Keyword.get(opts, :static, false))

  def size!(_, _), do: raise(ArgumentError, "Invalid WebP header")

  defp image_size!(
         <<type::binary-4, size::little-32, data::binary-size(size), _::binary-size(rem(size, 2)), rest::binary>>,
         canvas,
         static
       ) do
    case {type, data} do
      {"VP8X", <<flags, _::binary>>} when static and band(flags, 2) != 0 ->
        raise ArgumentError, "Animated WebP icon"

      {"VP8X", <<_::32, w::little-24, h::little-24>>} when is_nil(canvas) ->
        image_size!(rest, {w + 1, h + 1}, static)

      {"VP8 ", <<tag::little-24, 0x9D, 1, 0x2A, w::little-16, h::little-16, stream::binary>>}
      when band(tag, 1) == 0 and bsr(tag, 5) > 0 and bsr(tag, 5) < byte_size(stream) ->
        # The first partition must fit after the uncompressed keyframe header.
        frame_size!(canvas, {band(w, 0x3FFF), band(h, 0x3FFF)})

      {"VP8L", <<0x2F, bits::little-32, stream::binary>>} when bsr(bits, 29) == 0 and byte_size(stream) >= 3 ->
        if static, do: check_lossless_header!(stream)
        frame_size!(canvas, {band(bits, 0x3FFF) + 1, band(bsr(bits, 14), 0x3FFF) + 1})

      {"ANMF", <<_::48, w::little-24, h::little-24, _::32, frame::binary>>} when not static and not is_nil(canvas) ->
        # Animated frames may occupy only part of the canvas.
        image_size!(frame, {w + 1, h + 1}, true)
        canvas

      {kind, _} when kind not in ["VP8X", "VP8 ", "VP8L", "ANMF"] ->
        image_size!(rest, canvas, static)

      _ ->
        raise ArgumentError, "Invalid WebP frame"
    end
  end

  defp image_size!(_, _, _), do: raise(ArgumentError, "Incomplete WebP image")

  # VP8L is read least significant bit first. Without transforms, a color
  # cache or a prefix map, a normal prefix table starts in the first byte.
  # Its 4–19 three-bit code lengths cannot all be zero.
  defp check_lossless_header!(<<extra::4, 0::4, stream::binary>>) do
    bits = 3 * (4 + extra)
    bytes = div(bits + 7, 8)

    case stream do
      <<lengths::little-integer-unit(8)-size(^bytes), _::binary>> when band(lengths, bsl(1, bits) - 1) != 0 -> :ok
      _ -> raise ArgumentError, "Invalid WebP prefix table"
    end
  end

  defp check_lossless_header!(_), do: :ok

  defp frame_size!(canvas, size) do
    if canvas && canvas != size do
      raise ArgumentError, "Mismatched WebP canvas and frame dimensions"
    end

    size
  end
end
