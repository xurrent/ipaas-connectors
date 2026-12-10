require 'spec_helper'

describe IPaaS::Job::Outbound::TransientErrors do
  class TransientErrorsTestContext
    include IPaaS::Job::Context
  end

  let(:context) { TransientErrorsTestContext.new }
  let(:peer) { 'peeraddr=52.96.0.1:443' }

  def answers(error)
    [context.http_network_error?(error), context.http_request_unsent?(error), context.http_tls_refused?(error)]
  end

  describe 'a request that never left' do
    [
      [Faraday::ConnectionFailed, 'Failed to open TCP connection to outlook.office365.com:443 (Connection refused)'],
      [Faraday::ConnectionFailed, 'Failed to open TCP connection to outlook.office365.com:443 (getaddrinfo: nodename ' \
                                  'nor servname provided, or not known)',],
      [Faraday::ConnectionFailed, 'Net::OpenTimeout'],
      [Faraday::ConnectionFailed, 'Connection reset by peer - SSL_connect'],
      [Faraday::ConnectionFailed, 'Broken pipe - SSL_connect'],
      [Faraday::TimeoutError, 'Connection timed out - SSL_connect'],
      [Faraday::SSLError, 'SSL_connect SYSCALL returned=5 errno=0 state=SSLv3/TLS write client hello'],
      [Faraday::SSLError, 'SSL_connect returned=1 errno=0 peeraddr=52.96.0.1:443 state=error: unexpected eof while ' \
                          'reading',],
      [Faraday::SSLError, 'SSL_connect returned=1 errno=0 peeraddr=[2603:1026::1]:443 state=error: tlsv1 alert ' \
                          'internal error (SSL alert number 80)',],
    ].each do |klass, message|
      it "counts #{klass.name.demodulize} '#{message}' as unsent and not refused" do
        expect(answers(klass.new(message))).to eq([true, true, false])
      end
    end

    it 'counts the open timeout message the sandbox rebuilds as unsent' do
      message = 'Failed to open TCP connection to 10.255.255.1:443 (user specified timeout for 10.255.255.1:443)'
      expect(answers(Faraday::ConnectionFailed.new(Net::OpenTimeout.new(message)))).to eq([true, true, false])
    end
  end

  describe 'pattern edges no real error raises' do
    ["SSL_connect\tSYSCALL returned=5 errno=0 state=SSLv3/TLS write client hello",
     'Connection reset by peer - SSL_connect returned=1',].each do |message|
      it "counts #{message.inspect} as unsent, as the connector's patterns did" do
        expect(answers(Faraday::ConnectionFailed.new(message))).to eq([true, true, false])
      end
    end

    it 'counts only a bare Net::OpenTimeout as unsent, not one that says more' do
      expect(answers(Faraday::ConnectionFailed.new('Net::OpenTimeout (execution expired)'))).to eq([true, false, false])
    end
  end

  describe 'a TLS handshake the peer refuses' do
    ['state=error: certificate verify failed (unable to get local issuer certificate)',
     'state=error: certificate verify failed (hostname mismatch)',
     'state=SSLv3/TLS write client hello: wrong version number',
     'state=error: ssl/tls alert handshake failure (SSL alert number 40)',
     'state=error: tlsv1 alert protocol version (SSL alert number 70)',
     'state=error: ssl/tls alert bad certificate (SSL alert number 42)',
     'state=error: tlsv1 alert unknown ca (SSL alert number 48)',
     'state=error: tlsv1 unrecognized name (SSL alert number 112)',
     'state=error: tlsv1 alert no application protocol (SSL alert number 120)',
     'state=error: no protocols available',
     'state=error: decryption failed or bad record mac',
     'state=error: record layer failure',].each do |reason|
      it "counts '#{reason}' as refused, so a rerun cannot help" do
        refused = Faraday::SSLError.new("SSL_connect returned=1 errno=0 #{peer} #{reason}")
        expect(answers(refused)).to eq([true, false, true])
      end
    end
  end

  describe 'a request that may have reached the server' do
    [
      [Faraday::TimeoutError, 'Net::ReadTimeout with #<TCPSocket:(closed)>'],
      [Faraday::TimeoutError, 'Net::WriteTimeout with #<TCPSocket:(closed)>'],
      [Faraday::TimeoutError, 'The deadline has passed.'],
      [Faraday::ConnectionFailed, 'Connection reset by peer - SSL_read'],
      [Faraday::ConnectionFailed, 'end of file reached'],
      [Faraday::SSLError, 'SSL_read: unexpected eof while reading'],
      [Faraday::SSLError, 'SSL_read: tlsv13 alert certificate required (SSL alert number 116)'],
      [Faraday::SSLError, 'SSL_read: record layer failure'],
    ].each do |klass, message|
      it "counts #{klass.name.demodulize} '#{message}' as a network error that may have been sent" do
        expect(answers(klass.new(message))).to eq([true, false, false])
      end
    end
  end

  describe 'an error that is not a network failure' do
    it 'never counts an address the platform refuses as unsent, so it is not retried' do
      refused = IPaaS::Error.new('Failed to open TCP connection to 10.0.0.1:443 (Connections to this address are not ' \
                                 'allowed.)')
      expect(answers(refused)).to eq([false, false, false])
    end

    it 'still counts a refused handshake whatever class carries it, as the message alone decides' do
      refused = IPaaS::Error.new('SSL_connect returned=1 errno=0 state=error: certificate verify failed')
      expect(answers(refused)).to eq([false, false, true])
    end

    [nil, 'SSL_connect returned=1 errno=0 state=error: certificate verify failed', { message: 'SSL_connect' }]
      .each do |value|
        it "answers false, without raising, for #{value.class.name.downcase} #{value.inspect}" do
          expect(answers(value)).to eq([false, false, false])
        end
      end

    it 'leaves any other error alone' do
      expect(answers(ArgumentError.new('wrong number of arguments'))).to eq([false, false, false])
    end
  end
end
