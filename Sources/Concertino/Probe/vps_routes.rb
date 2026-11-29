# The installed Mihomo reads its existing profile as a file provider. Only public
# route metadata and measurements cross the boundary back to Concertino.
require 'yaml'
require 'json'
require 'socket'
require 'tmpdir'
require 'securerandom'
require 'open3'

module VPSRoutes
  BYTES = 4 * 1024 * 1024
  ATTEMPTS = 4
  module_function

  def routes(profile, hosts)
    begin
      info = File.stat(profile)
    rescue Errno::ENOENT
      return []
    end
    raise 'Invalid proxy profile' unless info.file? && info.size <= 12 * 1024 * 1024
    root = Psych.parse_file(profile).root
    raise 'Invalid proxy profile' unless root.is_a?(Psych::Nodes::Mapping)
    pair = root.children.each_slice(2).find { |key,_| key.is_a?(Psych::Nodes::Scalar) && key.value == 'proxies' }
    return [] unless pair
    raise 'Invalid proxy list' unless pair.last.is_a?(Psych::Nodes::Sequence)
    pair.last.children.map do |mapping|
      raise 'Invalid proxy entry' unless mapping.is_a?(Psych::Nodes::Mapping)
      node = {}
      mapping.children.each_slice(2) do |key,value|
        next unless key.is_a?(Psych::Nodes::Scalar) && %w[name type server port dialer-proxy].include?(key.value)
        node[key.value] = value.value if value.is_a?(Psych::Nodes::Scalar)
      end
      next unless hosts.include?(node['server'].to_s.downcase)
      kind = {'anytls' => 'AnyTLS', 'vless' => 'VLESS'}[node['type']]
      port = Integer(node['port'], exception: false)
      name = node['name']
      next unless kind
      raise 'Invalid proxy entry' unless port && (1..65535).cover?(port) && name.is_a?(String) && !name.empty?
      next unless node['dialer-proxy'].to_s.empty?
      {'name' => name, 'kind' => kind, 'port' => port}
    end.compact.uniq { |r| r['name'] }
  end

  def transfer(port, user, upload, url)
    size = upload ? 'size_upload' : 'size_download'
    args = ['/usr/bin/curl', '--disable', '--silent', '--globoff', '--noproxy', '', '--proxy', "http://127.0.0.1:#{port}",
            '--proxy-user', user, '--connect-timeout', '5', '--max-time', '15', '--max-filesize', BYTES.to_s,
            '--output', '/dev/null', '--write-out', "%{http_code} %{#{size}} %{time_total}"]
    args += ['--data-binary', "@#{upload}", '--header', 'Content-Type: application/octet-stream', '--header', 'Expect:'] if upload
    text, status = Open3.capture2(*args, '--url', url, err: File::NULL)
    return :timeout if status.exitstatus == 28
    code, count, elapsed = text.split
    return unless status.success? && (200...300).cover?(code.to_i) && count.to_i == BYTES && elapsed.to_f.positive?
    BYTES * 8 / elapsed.to_f / 1_000_000
  end

  def measure(nodes, profile, core, download_url, upload_url)
    raise 'Core unavailable' unless File.executable?(core)
    Dir.mktmpdir('concertino-vps-', '/private/tmp') do |dir|
      password = SecureRandom.hex(24)
      reservations = []
      child = nil
      begin
        listeners = []
        groups = []
        nodes.each_with_index do |route, i|
          sock = TCPServer.new('127.0.0.1', 0)
          reservations << sock
          group = "test-#{i}"
          groups << {'name'=>group, 'type'=>'select', 'use'=>['routes'], 'filter'=>"^#{Regexp.escape(route['name'])}$",
                     'empty-fallback'=>'REJECT', 'interval'=>0}
          listeners << {'name'=>"listener-#{i}", 'type'=>'http', 'listen'=>'127.0.0.1', 'port'=>sock.addr[1], 'proxy'=>group,
                        'users'=>[{'username'=>'probe','password'=>password}]}
        end
        controller = File.join(dir, 'control')
        cfg = {'mode'=>'rule','log-level'=>'silent','allow-lan'=>false,'external-controller-unix'=>controller,
               'listeners'=>listeners,'proxy-groups'=>groups,'rules'=>['MATCH,REJECT'],
               'proxy-providers'=>{'routes'=>{'type'=>'file','path'=>profile,'health-check'=>{'enable'=>false}}}}
        config = File.join(dir, 'config.json')
        File.write(config, JSON.generate(cfg), perm: 0600)
        payload = File.join(dir, 'payload')
        File.write(payload, "\0" * BYTES, perm: 0600)
        reservations.each(&:close)
        child = Process.spawn({'SAFE_PATHS'=>profile}, core, '-d', dir, '-f', config,
                              in: File::NULL, out: File::NULL, err: File::NULL)
        # A missing/mismatched provider must never be timed as a direct connection.
        ready = nodes.each_index.all? do |i|
          35.times.any? do
            info, status = Open3.capture2('/usr/bin/curl','--disable','--silent','--noproxy','*','--max-time','1',
                                         '--unix-socket',controller,"http://localhost/proxies/test-#{i}",err: File::NULL)
            break true if status.success? && (JSON.parse(info)['now'] == nodes[i]['name'] rescue false)
            sleep 0.08
            false
          end
        end
        raise 'Route unavailable' unless ready
        results = nodes.map { |r| r.merge('downloads'=>[], 'uploads'=>[], 'downloadTimeouts'=>0, 'uploadTimeouts'=>0, 'attempts'=>ATTEMPTS) }
        ATTEMPTS.times do |round|
          order = (0...nodes.count).to_a
          order.reverse! if round.odd?
          order.each do |i|
            port = listeners[i]['port']
            {'downloads'=>nil, 'uploads'=>payload}.each do |key,file|
              raise 'Parent exited' if Process.ppid == 1
              direction = file ? 'upload' : 'download'
              yield({'route'=>nodes[i]['name'], 'direction'=>direction}) if block_given?
              v = transfer(port, "probe:#{password}", file, file ? upload_url : download_url)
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
    mode, profile, core, download_url, upload_url, *hosts = ARGV
    nodes = VPSRoutes.routes(profile, hosts.map(&:downcase))
    STDOUT.sync = true
    if mode == 'measure' && !nodes.empty?
      nodes = VPSRoutes.measure(nodes, profile, core, download_url, upload_url) { |flow| puts JSON.generate(flow) }
    end
    puts JSON.generate(nodes)
  rescue StandardError
    exit 1
  end
end
