# Select local profile nodes for an isolated Mihomo instance. Only public route
# metadata and measurements cross the boundary back to Concertino.
require 'yaml'
require 'json'
require 'socket'
require 'ipaddr'
require 'timeout'
require 'tmpdir'
require 'securerandom'
require 'open3'

module VPSRoutes
  BYTES = 4 * 1024 * 1024
  ATTEMPTS = 4
  module_function

  MAX_PROFILE_BYTES = 12 * 1024 * 1024
  KINDS = {'anytls' => 'AnyTLS', 'vless' => 'VLESS'}.freeze
  RESERVED_NAMES = %w[DIRECT REJECT REJECT-DROP PASS COMPATIBLE GLOBAL].freeze

  def read_profile(file)
    File.open(file, File::RDONLY | File::NONBLOCK) do |input|
      info = input.stat
      raise 'Invalid proxy profile' unless info.file? && info.size <= MAX_PROFILE_BYTES
      data = input.read(MAX_PROFILE_BYTES + 1) || ''
      raise 'Invalid proxy profile' if data.bytesize > MAX_PROFILE_BYTES
      document = Psych.parse(data)
      root = document.root if document
      [yaml_null?(root) ? {} : fields(root), data]
    end
  end

  def yaml_null?(node)
    node.nil? || (node.is_a?(Psych::Nodes::Scalar) &&
      (node.tag == 'tag:yaml.org,2002:null' || (node.plain && node.tag.nil? && ['', '~', 'null'].include?(node.value.downcase))))
  end

  def fields(mapping)
    raise 'Invalid proxy mapping' unless mapping.is_a?(Psych::Nodes::Mapping)
    mapping.children.each_slice(2).each_with_object({}) do |(key, value), result|
      result[key.value] = value if key.is_a?(Psych::Nodes::Scalar)
    end
  end

  def scalar(node, default = nil)
    node.is_a?(Psych::Nodes::Scalar) && !yaml_null?(node) ? node.value : default
  end

  def proxy_list(profile, source)
    list = profile['proxies']
    return [] if yaml_null?(list)
    raise 'Invalid proxy list' unless list.is_a?(Psych::Nodes::Sequence)
    list.children.map do |mapping|
      parts = fields(mapping)
      values = parts.transform_values { |node| scalar(node) }
      # A merge or alias can supply a dialer that the simple metadata view cannot see.
      if parts.key?('<<') || (!yaml_null?(parts['dialer-proxy']) && values['dialer-proxy'].nil?)
        values['dialer-proxy'] = 'unresolved'
      end
      {parts: values, source: source}
    end
  end

  def provider_definitions(profile)
    providers = profile['proxy-providers']
    yaml_null?(providers) ? [] : fields(providers).values.reject { |definition| yaml_null?(definition) }
  end

  def local_provider_path(provider, directory)
    path = scalar(provider['path'])
    File.expand_path(path, directory) unless path.to_s.empty?
  end

  def profile_info(profile)
    config, = read_profile(profile)
    providers = provider_definitions(config).map do |definition|
      next unless definition.is_a?(Psych::Nodes::Mapping)
      provider = fields(definition)
      local_provider_path(provider, File.dirname(profile)) if scalar(provider['type']) == 'file'
    end.compact.uniq.sort
    {providers: providers, controller: scalar(config['external-controller-unix'])}
  end

  def local_provider(provider, directory)
    path = local_provider_path(provider, directory)
    raise 'Invalid local provider path' unless path
    profile, data = read_profile(path)
    matching = scalar(provider['filter'])
    excluded = scalar(provider['exclude-filter'])
    excluded_types = scalar(provider['exclude-type'], '').downcase.split('|')
    filters = {'filter' => matching, 'exclude-filter' => excluded, 'exclude-type' => scalar(provider['exclude-type'])&.downcase}.compact
    overrides = yaml_null?(provider['override']) ? {} : fields(provider['override'])
    known = %w[additional-prefix additional-suffix udp skip-cert-verify tfo mptcp ip-version interface-name routing-mark]
    raise 'Unsupported provider override' unless (overrides.keys - known).empty? &&
      overrides.values.all? { |value| value.is_a?(Psych::Nodes::Scalar) }
    return [] unless scalar(provider['dialer-proxy']).to_s.empty?
    override_values = overrides.each_with_object({}) do |(key, node), result|
      value = node.value
      result[key] = case key
                    when 'additional-prefix', 'additional-suffix', 'ip-version', 'interface-name'
                      value
                    when 'routing-mark'
                      Integer(value, 10)
                    else
                      {'true' => true, 'false' => false}.fetch(value.downcase)
                    end
    end
    source = {data: data, settings: filters}
    source[:settings]['override'] = override_values unless override_values.empty?
    include_name = Regexp.new(matching) if matching && !matching.empty?
    exclude_name = Regexp.new(excluded) if excluded && !excluded.empty?
    prefix = scalar(overrides['additional-prefix'], '')
    suffix = scalar(overrides['additional-suffix'], '')

    proxy_list(profile, source).map do |node|
      parts = node[:parts]
      name = parts['name']
      raise 'Invalid proxy name' unless name
      next if include_name && !include_name.match?(name)
      next if exclude_name && exclude_name.match?(name)
      next if excluded_types.include?(parts['type'].to_s.downcase)
      parts['name'] = prefix + name + suffix
      node
    end.compact
  end

  def normalized_host(value)
    return unless value.is_a?(String)
    host = value.downcase.sub(/\.$/, '')
    host = host[1...-1] if host.start_with?('[') && host.end_with?(']')
    numeric_address(host) || (host if /\A[a-z0-9_.-]+\z/.match?(host))
  end

  def numeric_address(host)
    return unless host.is_a?(String) && /\A[0-9a-f:.]+\z/i.match?(host)
    IPAddr.new(host).native.to_s
  rescue IPAddr::InvalidAddressError
    nil
  end

  def resolve(host)
    Addrinfo.getaddrinfo(host, nil, :UNSPEC, :STREAM).map(&:ip_address)
  rescue SocketError, SystemCallError
    []
  end

  def discover_nodes(profile, host, resolver: method(:resolve))
    begin
      config, data = read_profile(profile)
    rescue Errno::ENOENT
      return [[], false]
    end
    proxies = proxy_list(config, {data: data, settings: {}})
    incomplete = false
    provider_definitions(config).each do |definition|
      begin
        provider = fields(definition)
        next unless scalar(provider['type']) == 'file'
        proxies.concat(local_provider(provider, File.dirname(profile)))
      rescue StandardError
        incomplete = true
      end
    end

    names = proxies.group_by { |node| node[:parts]['name'] }
    candidates = proxies.map do |node|
      proxy = node[:parts]
      kind = KINDS[proxy['type'].to_s.downcase]
      server = normalized_host(proxy['server'])
      next unless kind && server && proxy['dialer-proxy'].to_s.empty?
      node.merge(server: server, kind: kind)
    end.compact
    host = normalized_host(host)
    raise 'Invalid proxy destination' unless host
    exact, unmatched = candidates.partition { |node| node[:server] == host }
    addresses = Hash.new do |cache, host|
      ip = numeric_address(host)
      cache[host] = ip ? [ip] : resolver.call(host).map { |value| numeric_address(value) }.compact.uniq
    end

    # Search only the remaining candidates and retain exact matches if DNS cannot
    # identify one host. If the alias search times out, discard its partial results.
    aliases = begin
      Timeout.timeout(3) do
        unmatched.select do |node|
          server = node[:server]
          host_ip = numeric_address(host)
          server_ip = numeric_address(server)
          next false unless host_ip.nil? != server_ip.nil?
          literal = host_ip || server_ip
          name = host_ip ? server : host
          # A literal pins the address family even if the hostname also has
          # records for the other family. Multiple answers in its own family
          # still cannot identify one VPS.
          resolved = addresses[name]
          incomplete = true if resolved.empty?
          answers = resolved.select { |address| address.include?(':') == literal.include?(':') }
          same_address = answers == [literal]
          incomplete = true if !same_address && answers.include?(literal)
          same_address
        end
      end
    rescue Timeout::Error
      incomplete = true
      []
    end
    resolved_names = aliases.reject { |node| numeric_address(node[:server]) }.map { |node| node[:server] }.uniq
    if resolved_names.length > 1
      incomplete = true
      aliases = []
    end

    routing = {interface: scalar(config['interface-name']), controller: scalar(config['external-controller-unix'])}
    routes = (exact + aliases).map do |node|
      proxy = node[:parts]
      name = proxy['name']
      port = Integer(proxy['port'].to_s, 10, exception: false)
      raise 'Invalid proxy entry' unless port && (1..65535).cover?(port) && name.is_a?(String) && !name.empty?
      if names[name].length != 1 || RESERVED_NAMES.include?(name)
        incomplete = true
        next
      end
      pinned = !proxy['interface-name'].to_s.empty? || !node[:source][:settings].dig('override', 'interface-name').to_s.empty?
      version = node[:source][:settings].dig('override', 'ip-version') || proxy['ip-version']
      {metadata: {'name' => name, 'kind' => node[:kind], 'port' => port}, source: node[:source],
       server: node[:server], ip_version: version, pinned: pinned, routing: routing}
    end.compact.uniq { |route| route[:metadata]['name'] }
    raise 'Proxy routes could not be identified' if routes.empty? && incomplete
    [routes, incomplete]
  end

  def route_discovery(profile, host, resolver: method(:resolve))
    nodes, incomplete = discover_nodes(profile, host, resolver: resolver)
    {routes: nodes.map { |node| node[:metadata] }, incomplete: incomplete}
  end

  def matched_nodes(profile, host)
    discover_nodes(profile, host).first
  end

  def routes(profile, host, resolver: method(:resolve))
    route_discovery(profile, host, resolver: resolver)[:routes]
  end

  def exact_name_filter(name)
    # Mihomo uses Go RE2 syntax and treats backticks as filter separators.
    pattern = name.gsub(/[\\.+*?()|\[\]{}^$]/) { |char| '\\' + char }.gsub('`') { '\\x60' }
    '^' + pattern + '$'
  end

  def transfer(port, password, upload, url)
    size = upload ? 'size_upload' : 'size_download'
    args = ['/usr/bin/curl', '--disable', '--config', '-', '--silent', '--globoff', '--proto', '=https',
            '--noproxy', '', '--proxy', "http://127.0.0.1:#{port}", '--connect-timeout', '5', '--max-time', '15', '--max-filesize', BYTES.to_s,
            '--output', '/dev/null', '--write-out', "%{http_code} %{#{size}} %{time_total}"]
    args += ['--data-binary', "@#{upload}", '--header', 'Content-Type: application/octet-stream', '--header', 'Expect:'] if upload
    credential = "proxy-user = \"probe:#{password}\"\n"
    text, status = Open3.capture2(*args, '--url', url, stdin_data: credential, err: File::NULL)
    return :timeout if status.exitstatus == 28
    code, count, elapsed = text.split
    return unless status.success? && (200...300).cover?(code.to_i) && count.to_i == BYTES && elapsed.to_f.positive?
    BYTES * 8 / elapsed.to_f / 1_000_000
  end

  def live_routing(controller)
    # Clash Verge's service can override the socket in its generated profile.
    name = 'verge-mihomo.sock'
    sockets = ["/var/run/clash-verge-service/users/#{Process.uid}/#{name}", controller, File.join(Dir.tmpdir, name)]
    # An app-owned engine never falls back to a second client's socket.
    sockets = [controller] if controller && File.basename(controller).match?(/\A(?:m|c-[a-f0-9]{10})\.sock\z/)
    sockets.compact.uniq.each do |path|
      next unless path.start_with?('/') && File.socket?(path)
      body, status = Open3.capture2('/usr/bin/curl', '--disable', '--silent', '--fail', '--noproxy', '*',
                                    '--max-time', '2', '--max-filesize', '1048576', '--unix-socket', path,
                                    'http://localhost/configs', err: File::NULL)
      next unless status.success?
      settings = JSON.parse(body)
      return settings if settings.is_a?(Hash) && (settings['tun'].is_a?(Hash) || settings['interface-name'].is_a?(String))
    rescue SystemCallError, JSON::ParserError, ArgumentError
      next
    end
    {}
  end

  def route_interface(destination, ipv6)
    output, status = Open3.capture2('/sbin/route', '-n', 'get', ipv6 ? '-inet6' : '-inet', destination, err: File::NULL)
    output[/^\s*interface:\s*(\S+)/, 1] if status.success?
  end

  def tun_egress(server, device, defaults, ip_version = nil)
    literal = numeric_address(server)
    addresses = literal ? [literal] : Timeout.timeout(3) { resolve(server) }.map { |ip| numeric_address(ip) }.compact.uniq
    unless literal
      addresses.select! { |ip| ip.include?(':') == (ip_version == 'ipv6') } if %w[ipv4 ipv6].include?(ip_version)
      return :unavailable if addresses.empty?
    end
    hops = addresses.map { |ip| [ip.include?(':'), route_interface(ip, ip.include?(':'))] }
    # Only correct routes intercepted by this Clash instance. Keep split VPN and LAN routes.
    return unless hops.any? { |_, interface| interface == device }
    interfaces = hops.reject { |_, interface| interface.nil? }.map do |ipv6, interface|
      interface == device ? defaults[ipv6] : interface
    end.uniq
    return interfaces.first if interfaces.size == 1 && interfaces.first && interfaces.first != device
    :unavailable
  rescue Timeout::Error, SystemCallError
    :unavailable
  end

  def measure(selected, core, download_url, upload_url, &progress)
    return [] if selected.empty?
    profile = selected.first.fetch(:routing, {})
    live = live_routing(profile[:controller])
    fixed = live.fetch('interface-name', profile[:interface])
    tun = live['tun']
    device = tun['device'] if tun.is_a?(Hash) && tun['enable'] == true && tun['auto-detect-interface'] == true
    defaults = Hash.new { |cache, ipv6| cache[ipv6] = route_interface('default', ipv6) }
    egress = Hash.new { |cache, key| cache[key] = tun_egress(key.first, device, defaults, key.last) }
    batches = selected.group_by do |node|
      if fixed.is_a?(String) && !fixed.empty?
        fixed
      elsif !device.to_s.empty? && !node[:pinned]
        egress[[node[:server], node[:ip_version]]]
      end
    end
    batches.flat_map do |interface, nodes|
      if interface == :unavailable
        nodes.map { |node| node[:metadata].merge('unavailable' => true) }
      else
        measure_batch(nodes, core, download_url, upload_url, interface, &progress)
      end
    end
  end

  def measure_batch(selected, core, download_url, upload_url, interface)
    nodes = selected.map { |node| node[:metadata] }
    raise 'Core unavailable' unless File.executable?(core)
    Dir.mktmpdir('concertino-vps-', '/private/tmp') do |dir|
      password = SecureRandom.hex(24)
      reservations = []
      child = nil
      begin
        listeners = []
        groups = []
        group_prefix = 'concertino-test-' + SecureRandom.hex(4)
        providers = {}
        provider_ids = {}
        selected.map { |node| node[:source] }.uniq(&:object_id).each_with_index do |source, i|
          name = "routes-#{i}"
          path = File.join(dir, name + '.yaml')
          File.write(path, source[:data], perm: 0600)
          providers[name] = source[:settings].merge('type' => 'file', 'path' => path,
                                                      'health-check' => {'enable' => false})
          provider_ids[source.object_id] = name
        end
        nodes.each_with_index do |route, i|
          sock = TCPServer.new('127.0.0.1', 0)
          reservations << sock
          group = "#{group_prefix}-#{i}"
          provider = provider_ids.fetch(selected[i][:source].object_id)
          groups << {'name' => group, 'type' => 'select', 'use' => [provider],
                     'filter' => exact_name_filter(route['name']), 'empty-fallback' => 'REJECT', 'interval' => 0}
          listeners << {'name'=>"listener-#{i}", 'type'=>'http', 'listen'=>'127.0.0.1', 'port'=>sock.addr[1], 'proxy'=>group,
                        'users'=>[{'username'=>'probe','password'=>password}]}
        end
        controller = File.join(dir, 'control')
        cfg = {'mode'=>'rule','log-level'=>'silent','allow-lan'=>false,'external-controller-unix'=>controller,
               'listeners'=>listeners,'proxy-groups'=>groups,'rules'=>['MATCH,REJECT'],
               'proxy-providers'=>providers}
        cfg['interface-name'] = interface if interface
        config = File.join(dir, 'config.json')
        File.write(config, JSON.generate(cfg), perm: 0600)
        payload = File.join(dir, 'payload')
        File.write(payload, SecureRandom.random_bytes(BYTES), perm: 0600)
        reservations.each(&:close)
        child = Process.spawn(core, '-d', dir, '-f', config,
                              in: File::NULL, out: File::NULL, err: File::NULL)
        # A missing or mismatched route must never be timed as a direct connection.
        pending = nodes.each_index.to_a
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        35.times do
          pending.reject! do |i|
            next false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            info, status = Open3.capture2('/usr/bin/curl','--disable','--silent','--noproxy','*','--max-time','1',
                                         '--unix-socket',controller,"http://localhost/proxies/#{groups[i]['name']}",err: File::NULL)
            status.success? && (JSON.parse(info)['now'] == nodes[i]['name'] rescue false)
          end
          break if pending.empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          sleep 0.08
        end
        ready = nodes.each_index.to_a - pending
        results = nodes.each_with_index.map do |route, i|
          if pending.include?(i)
            route.merge('unavailable' => true)
          else
            route.merge('downloads'=>[], 'uploads'=>[], 'downloadTimeouts'=>0, 'uploadTimeouts'=>0, 'attempts'=>ATTEMPTS)
          end
        end
        ATTEMPTS.times do |round|
          order = round.odd? ? ready.reverse : ready
          order.each do |i|
            port = listeners[i]['port']
            {'downloads'=>nil, 'uploads'=>payload}.each do |key,file|
              raise 'Parent exited' if Process.ppid == 1
              direction = file ? 'upload' : 'download'
              yield({'route'=>nodes[i]['name'], 'direction'=>direction}) if block_given?
              v = transfer(port, password, file, file ? upload_url : download_url)
              if v == :timeout
                results[i][direction + 'Timeouts'] += 1
              elsif v
                results[i][key] << v
              end
            end
          end
        end
        results
      ensure
        reservations.each { |s| s.close unless s.closed? }
        if child
          Process.kill('TERM', child) rescue nil
          Process.wait(child) rescue nil
        end
      end
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  begin
    mode, profile, core, download_url, upload_url, host = ARGV
    STDOUT.sync = true
    if mode == 'dependencies'
      nodes = VPSRoutes.profile_info(profile)[:providers]
    elsif mode == 'profile-info'
      nodes = VPSRoutes.profile_info(profile)
    elsif mode == 'discover'
      nodes = VPSRoutes.route_discovery(profile, ARGV.fetch(2))
    elsif mode == 'measure'
      selected = VPSRoutes.matched_nodes(profile, host)
      nodes = selected.empty? ? [] : VPSRoutes.measure(selected, core, download_url, upload_url) { |flow| puts JSON.generate(flow) }
    else
      nodes = VPSRoutes.routes(profile, host)
    end
    puts JSON.generate(nodes)
  rescue StandardError
    exit 1
  end
end
