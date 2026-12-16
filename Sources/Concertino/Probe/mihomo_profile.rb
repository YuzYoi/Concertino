# Read data only. Never evaluate JavaScript, Ruby objects or shell snippets from
# profiles. The caller consumes stdout in memory and discards error details.
require 'json'
require 'psych'

module MihomoProfile
  MAX_BYTES = 12 * 1024 * 1024
  module_function

  def document(path)
    data = File.open(path, File::RDONLY | File::NONBLOCK | File::NOFOLLOW) do |input|
      raise unless input.stat.file? && input.stat.size <= MAX_BYTES
      input.read(MAX_BYTES + 1)
    end
    raise if data.nil? || data.bytesize > MAX_BYTES
    stream = Psych.parse_stream(data)
    raise unless stream.children.size == 1
    value = decode(stream.children.first.root)
    raise unless value.is_a?(Hash)
    value
  end

  # Use a data-only YAML 1.2 subset. A bare :1053 is a listen address,
  # never a Ruby symbol. Anchors cannot expand into unbounded structures.
  def decode(node, depth = 0)
    raise if depth > 48 || node.tag
    case node
    when Psych::Nodes::Mapping
      node.children.each_slice(2).each_with_object({}) do |(key, value), output|
        raise unless key.is_a?(Psych::Nodes::Scalar) && !key.tag && key.value != '<<' && !output.key?(key.value)
        output[key.value] = decode(value, depth + 1)
      end
    when Psych::Nodes::Sequence
      node.children.map { |child| decode(child, depth + 1) }
    when Psych::Nodes::Scalar
      text = node.value
      return text unless node.plain
      case text
      when /\A(null|~|)\z/i then nil
      when /\Atrue\z/i then true
      when /\Afalse\z/i then false
      when /\A-?(0|[1-9][0-9]{0,17})\z/ then Integer(text, 10)
      when /\A-?[0-9]{1,16}\.[0-9]{1,16}\z/ then Float(text)
      else text
      end
    else raise
    end
  end

end

if __FILE__ == $PROGRAM_NAME
  begin
    mode, path = ARGV
    raise unless mode == 'file'
    value = {'profile' => MihomoProfile.document(path)}
    STDOUT.write(JSON.generate(value))
  rescue StandardError, SystemStackError
    exit 1
  end
end
