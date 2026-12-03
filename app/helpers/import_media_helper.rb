# Wording for remote media found by an import (File and Feed imports), so
# both say the same thing: what was found, and that the Media importer can
# fetch it later as long as the old site still serves the files.
module ImportMediaHelper
  # "12 images, 9 audio files and 1 video"
  def media_count_phrase(counts)
    nouns = { images: "image", audio: "audio file", video: "video" }
    counts.sort_by { |type, _| nouns.keys.index(type.to_sym) || 9 }
          .map { |type, n| pluralize(n, nouns[type.to_sym] || "file") }
          .to_sentence
  end

  # The sentence after an import. counts: { images: 3, ... }; fetching: the
  # import queued them for the Media importer.
  def remote_media_notice(counts, fetching:)
    return "" if counts.blank?

    total = counts.values.sum
    if fetching
      " Downloading #{pluralize(total, 'external media file')} in the background — track progress on Media Imports."
    else
      " #{pluralize(total, 'external media file')} #{total == 1 ? 'is' : 'are'} still hosted elsewhere — download #{total == 1 ? 'it' : 'them'} from Media Imports while still online."
    end
  end

  def missing_media_notice(missing)
    return "" if missing.blank?

    " #{pluralize(missing.size, 'referenced media file')} #{missing.size == 1 ? "wasn't" : "weren't"} found in the upload."
  end
end
