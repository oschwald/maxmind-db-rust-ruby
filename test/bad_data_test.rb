# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'

class BadDataTest < Minitest::Test
  include ChildProcessHelper

  TEST_DATA_DIR = File.join(__dir__, 'data', 'MaxMind-DB', 'test-data')
  EMPTY_METADATA_PATHS = Dir[File.join(__dir__, 'data', 'MaxMind-DB', 'bad-data', 'libmaxminddb',
                                       'libmaxminddb-empty-*-last-in-metadata.mmdb')].freeze
  BAD_DATA_PATHS = (Dir[File.join(__dir__, 'data', 'MaxMind-DB', 'bad-data', '**', '*.mmdb')] - EMPTY_METADATA_PATHS).freeze
  PATH_MODES = [
    MaxMind::DB::Rust::MODE_MMAP,
    MaxMind::DB::Rust::MODE_MEMORY,
  ].freeze

  def test_bad_data_corpus_raises_invalid_database_error
    refute_empty BAD_DATA_PATHS

    PATH_MODES.each do |mode|
      BAD_DATA_PATHS.each do |path|
        assert_bad_database_rejected(path, mode)
      end
    end
  end

  def test_empty_containers_at_end_of_metadata_can_be_read
    assert_equal 2, EMPTY_METADATA_PATHS.length

    PATH_MODES.each do |mode|
      EMPTY_METADATA_PATHS.each do |path|
        reader = MaxMind::DB::Rust::Reader.new(path, mode: mode)

        assert_empty reader.metadata.description
        assert_empty reader.metadata.languages
        assert_equal({ 'ip' => 'test' }, reader.get('1.1.1.1'))
      ensure
        reader&.close
      end
    end
  end

  def test_lookup_resource_limits_raise_invalid_database_error
    reader = resource_limited_reader
    ip = '1.2.3.4'

    [
      [:get, ip],
      [:get_with_prefix_length, ip],
      [:get_path, ip, []],
      [:get_many, [ip]],
      [:get_many, [ip].each],
      [:get_many_path, [ip], []],
      [:get_many_path, [ip].each, []],
    ].each do |method, *args|
      error = assert_raises(MaxMind::DB::Rust::InvalidDatabaseError, method.to_s) do
        reader.public_send(method, *args)
      end

      assert_match(/bad data/, error.message)
    end
  ensure
    reader&.close
  end

  def test_iteration_resource_limits_raise_invalid_database_error
    reader = resource_limited_reader

    error = assert_raises(MaxMind::DB::Rust::InvalidDatabaseError) { reader.each.to_a }

    assert_match(/resource limit exceeded.*maximum number of data structure values/, error.message)
  ensure
    reader&.close
  end

  def test_iteration_rejects_a_corrupt_record
    path = File.join(TEST_DATA_DIR, 'GeoIP2-City-Test-Broken-Double-Format.mmdb')
    reader = MaxMind::DB::Rust::Reader.new(path)

    error = assert_raises(MaxMind::DB::Rust::InvalidDatabaseError) { reader.to_a }

    assert_match(/bad data/, error.message)
  ensure
    reader&.close
  end

  def test_payload_resource_limit_raises_invalid_database_error
    path = File.join(TEST_DATA_DIR, 'MaxMind-DB-test-decoder-payload-limit-over.mmdb')
    reader = MaxMind::DB::Rust::Reader.new(path)

    assert_raises(MaxMind::DB::Rust::InvalidDatabaseError) { reader.get('1.2.3.4') }
  ensure
    reader&.close
  end

  def test_records_at_resource_limits_can_be_read
    %w[value payload].each do |limit|
      path = File.join(TEST_DATA_DIR, "MaxMind-DB-test-decoder-#{limit}-limit.mmdb")
      reader = MaxMind::DB::Rust::Reader.new(path)

      refute_nil reader.get('1.2.3.4')
    ensure
      reader&.close
    end
  end

  def test_metadata_resource_limit_raises_invalid_database_error
    path = File.join(TEST_DATA_DIR, 'MaxMind-DB-test-metadata-payload-limit.mmdb')

    PATH_MODES.each do |mode|
      assert_raises(MaxMind::DB::Rust::InvalidDatabaseError) do
        MaxMind::DB::Rust::Reader.new(path, mode: mode)
      end
    end
  end

  def test_database_without_languages_metadata_opens
    database = handmade_database(tree: one_node_tree(1 + 16, 1), languages: false)
    reader = MaxMind::DB::Rust::Reader.new(database, mode: MaxMind::DB::Rust::MODE_PARAM_IS_BUFFER)

    assert_empty reader.metadata.languages
    assert_equal({ 'a' => 'b' }, reader.get('1.1.1.1'))
  ensure
    reader&.close
  end

  def test_search_tree_cycle_raises_invalid_database_error
    # The left record points back to node 0, so a lookup of 0.0.0.0 uses every
    # address bit without reaching data.
    database = handmade_database(tree: one_node_tree(0, 1))
    reader = MaxMind::DB::Rust::Reader.new(database, mode: MaxMind::DB::Rust::MODE_PARAM_IS_BUFFER)

    assert_raises(MaxMind::DB::Rust::InvalidDatabaseError) { reader.get('0.0.0.0') }
    assert_raises(MaxMind::DB::Rust::InvalidDatabaseError) { reader.get_with_prefix_length('0.0.0.0') }
    error = assert_raises(MaxMind::DB::Rust::InvalidDatabaseError) { reader.first }

    assert_match(/bad data/, error.message)
  ensure
    reader&.close
  end

  # Without the visit limit these calls can hang, so run them in a child process.
  def test_tree_with_too_many_paths_raises_invalid_database_error
    database = many_paths_database(97)

    ['each {}', "each('::/0') {}", 'each.next', 'first', 'to_a', 'verify'].each do |call|
      out, message = run_until_invalid_database_error(database, call)

      assert_empty out, call
      assert_match(/visited too many search tree nodes/, message, call)
    end
  end

  def test_tree_with_too_many_paths_yields_networks_before_the_error
    out, message = run_until_invalid_database_error(many_paths_database(97 + 16), 'each { |network, _| puts network }')

    assert_equal %w[0.0.0.0 128.0.0.0], out.split
    assert_match(/visited too many search tree nodes/, message)
  end

  def test_timeout_and_other_threads_can_interrupt_a_long_iteration_step
    run_long_step_child(<<~RUBY)
      require 'timeout'

      # Keep GC from hiding a leaked iterator when we check the mapping.
      GC.disable
      if File.readable?('/proc/self/maps')
        mapped = -> { File.foreach('/proc/self/maps').any? { |line| line.include?(path) } }
        abort 'database was never mapped' unless mapped.call
      end

      ready = Queue.new
      ticks = 0
      ticker = Thread.new do
        ready << true
        loop do
          sleep 0.01
          ticks += 1
        end
      end
      ready.pop
      begin
        Timeout.timeout(0.5) do
          ticks = 0
          reader.first
        ensure
          ticker.kill
        end
        abort 'first returned without a timeout'
      rescue Timeout::Error
        ticker.join
        abort 'another thread could not run during first' if ticks < 2
      end

      abort 'reader unusable after timeout' unless reader.get('128.0.0.0') == { 'a' => 'b' }
      reader.close
      abort 'close left the database mapped after timeout' if mapped&.call
    RUBY
  end

  def test_sigint_interrupts_a_long_iteration_step
    skip 'Requires POSIX signals' if Gem.win_platform?

    run_long_step_child(<<~RUBY)
      Signal.trap('INT', 'DEFAULT')
      sender = Thread.new do
        sleep 0.05
        Process.kill('INT', Process.pid)
      end
      begin
        reader.first
        abort 'first returned without an interrupt'
      rescue Interrupt
        sender.join
      end
    RUBY
  end

  def test_iteration_resumes_after_a_signal_handler_calls_ruby
    skip 'Requires POSIX signals' if Gem.win_platform?

    run_long_step_child(<<~RUBY)
      record = nil
      Signal.trap('USR1') { record = reader.get('128.0.0.0') }
      sender = Thread.new do
        sleep 0.05
        Process.kill('USR1', Process.pid)
      end
      rows = reader.map do |network, data|
        abort 'signal handler did not run before the first result' unless record == { 'a' => 'b' }
        [network.to_s, network.prefix, data]
      end
      sender.join
      abort 'iteration lost its position' unless rows == [['128.0.0.0', 1, { 'a' => 'b' }]]
    RUBY
  end

  def test_iteration_resumes_after_an_interrupt_check
    reader = MaxMind::DB::Rust::Reader.new(long_step_database(21), mode: MaxMind::DB::Rust::MODE_PARAM_IS_BUFFER)

    rows = reader.map { |network, data| [network.to_s, network.prefix, data] }

    assert_equal [['128.0.0.0', 1, { 'a' => 'b' }]], rows
  ensure
    reader&.close
  end

  def test_verify_accepts_identical_subtrees_stored_once
    # Every /16 has the same record, so each level needs only one node.
    nodes = 16
    record = nodes + 16
    tree = (1..nodes).map { |child| one_node_tree(*[child == nodes ? record : child] * 2) }.join
    reader = MaxMind::DB::Rust::Reader.new(handmade_database(tree:), mode: MaxMind::DB::Rust::MODE_PARAM_IS_BUFFER)

    assert reader.verify
  ensure
    reader&.close
  end

  private

  # Builds an IPv6 database in which both records of each of the 96 nodes above
  # the IPv4 subtree point to the next node. That gives 2^96 paths to the
  # subtree. Iteration skips all but one of them as aliases.
  def many_paths_database(ipv4_record)
    tree = (1..96).map { |child| one_node_tree(child, child) }.join + one_node_tree(ipv4_record, ipv4_record)
    handmade_database(tree:, ip_version: 6)
  end

  def run_long_step_child(body)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'long-step.mmdb')
      File.binwrite(path, long_step_database(29))
      status, _out, err = run_child(<<~RUBY)
        $LOAD_PATH.unshift(#{File.expand_path('../lib', __dir__).dump})
        require 'maxmind/db/rust'

        path = File.realpath(#{path.dump})
        reader = MaxMind::DB::Rust::Reader.new(path, mode: MaxMind::DB::Rust::MODE_MMAP)
        #{body}
      RUBY

      assert_predicate status, :success?, err
    end
  end

  # Both branches at each level on the left lead to the same empty subtree.
  # Reaching the record on the right takes 2^depth visits, including the root.
  # Pad the tree so the limit of 128 visits per node allows the whole walk.
  def long_step_database(depth)
    nodes = (2**depth) / 128
    tree = one_node_tree(1, nodes + 16)
    (2..depth).each { |child| tree << one_node_tree(child, child) }
    tree << one_node_tree(nodes, nodes)
    handmade_database(tree: tree.ljust(nodes * 6, "\0"))
  end

  # Returns the output of the call and the message of its error.
  def run_until_invalid_database_error(database, call)
    status, out, err = run_child(<<~RUBY)
      $LOAD_PATH.unshift(#{File.expand_path('../lib', __dir__).dump})
      require 'maxmind/db/rust'

      reader = MaxMind::DB::Rust::Reader.new(#{database.dump}.b, mode: MaxMind::DB::Rust::MODE_PARAM_IS_BUFFER)
      begin
        reader.#{call}
        abort 'no error'
      rescue MaxMind::DB::Rust::InvalidDatabaseError => e
        warn e.message
      end
    RUBY

    assert_predicate status, :success?, "#{call}: #{err}"
    [out, err]
  end

  def resource_limited_reader
    path = File.join(TEST_DATA_DIR, 'MaxMind-DB-test-decoder-value-limit-over.mmdb')
    MaxMind::DB::Rust::Reader.new(path)
  end

  def assert_bad_database_rejected(path, mode)
    error = assert_raises(MaxMind::DB::Rust::InvalidDatabaseError, "#{path} #{mode}") do
      open_lookup_and_verify_bad_database(path, mode)
    end

    assert_match(/bad data|valid MaxMind DB file|Database verification failed/, error.message)
  end

  def open_lookup_and_verify_bad_database(path, mode)
    reader = MaxMind::DB::Rust::Reader.new(path, mode: mode)
    reader.get('1.1.1.1')
    reader.get('128.0.0.1')
    # Some corpus files only contain corruption outside these lookup paths.
    reader.verify
  ensure
    reader&.close
  end

  # Builds a database with 24-bit records whose data section holds the map
  # {"a" => "b"}.
  def handmade_database(tree:, ip_version: 4, languages: true)
    metadata = [
      ['binary_format_major_version', mmdb_uint16(2)],
      ['binary_format_minor_version', mmdb_uint16(0)],
      ['build_epoch', mmdb_control(9, 8, [1].pack('Q>'))],
      ['database_type', mmdb_string('Test')],
      ['description', mmdb_map([['en', mmdb_string('Test')]])],
      ['ip_version', mmdb_uint16(ip_version)],
    ]
    metadata << ['languages', mmdb_control(11, 1, mmdb_string('en'))] if languages
    metadata << ['node_count', mmdb_control(6, 4, [tree.bytesize / 6].pack('N'))]
    metadata << ['record_size', mmdb_uint16(24)]
    data = mmdb_map([['a', mmdb_string('b')]])

    tree + ("\0" * 16) + data + "\xAB\xCD\xEFMaxMind.com".b + mmdb_map(metadata)
  end

  def one_node_tree(left, right)
    [left].pack('N')[1, 3] + [right].pack('N')[1, 3]
  end

  def mmdb_control(type, size, payload)
    header = type <= 7 ? [(type << 5) | size].pack('C') : [size, type - 7].pack('CC')
    (header + payload).b
  end

  def mmdb_string(value) = mmdb_control(2, value.bytesize, value.b)

  def mmdb_uint16(value) = mmdb_control(5, 2, [value].pack('n'))

  def mmdb_map(pairs)
    mmdb_control(7, pairs.size, pairs.map { |key, value| mmdb_string(key) + value }.join.b)
  end
end
