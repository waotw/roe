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
  # COPY: remote media after an import
  def remote_media_notice(counts, fetching:)
    return "" if counts.blank?

    total = counts.values.sum
    if fetching
      " Fetching #{pluralize(total, 'media file')} from the old site in the background. Media Imports shows how it's going."
    else
      " #{pluralize(total, 'media file')} #{total == 1 ? 'is' : 'are'} still on the old site. Fetch them from Media Imports while they're still online."
    end
  end

  # COPY: media the content points at that wasn't in the ZIP
  def missing_media_notice(missing)
    return "" if missing.blank?

    " #{pluralize(missing.size, 'media file')} the content points to #{missing.size == 1 ? "wasn't" : "weren't"} in the ZIP."
  end
end
