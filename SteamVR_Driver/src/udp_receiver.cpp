#include "udp_receiver.h"
#include <iostream>
#include <cstring>
#include <utility>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#pragma comment(lib, "ws2_32.lib")
typedef int socklen_t;
#else
#include <sys/socket.h>
#include <sys/select.h>
#include <netinet/in.h>
#include <unistd.h>
#define SOCKET int
#define INVALID_SOCKET -1
#define SOCKET_ERROR -1
#define closesocket close
#endif

UDPReceiver::UDPReceiver() : m_port(9050), m_running(false) {}

UDPReceiver::~UDPReceiver() {
    Stop();
}

bool UDPReceiver::Start(uint16_t port, PacketCallback callback) {
    if (m_running.load()) {
        return false;
    }
    if (m_thread.joinable()) {
        m_thread.join();
    }

    m_port = port;
    m_callback = std::move(callback);
    m_running.store(true);
    m_thread = std::thread(&UDPReceiver::ReceiveLoop, this);
    return true;
}

void UDPReceiver::Stop() {
    m_running.store(false);
    // ReceiveLoop polls with a short select timeout, so joining cannot wait
    // forever for another UDP datagram to arrive.
    if (m_thread.joinable()) {
        m_thread.join();
    }
    m_callback = nullptr;
}

void UDPReceiver::ReceiveLoop() {
#ifdef _WIN32
    WSADATA wsaData;
    if (WSAStartup(MAKEWORD(2, 2), &wsaData) != 0) {
        m_running.store(false);
        return;
    }
#endif

    SOCKET sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sock == INVALID_SOCKET) {
#ifdef _WIN32
        WSACleanup();
#endif
        m_running.store(false);
        return;
    }

    sockaddr_in serverAddr{};
    serverAddr.sin_family = AF_INET;
    serverAddr.sin_addr.s_addr = INADDR_ANY;
    serverAddr.sin_port = htons(m_port);

    if (bind(sock, reinterpret_cast<sockaddr*>(&serverAddr), sizeof(serverAddr)) == SOCKET_ERROR) {
        closesocket(sock);
#ifdef _WIN32
        WSACleanup();
#endif
        m_running.store(false);
        return;
    }

    uint8_t buffer[2048];

    while (m_running.load()) {
        fd_set readSet;
        FD_ZERO(&readSet);
        FD_SET(sock, &readSet);

        // A bounded wait makes Stop() responsive without closing a socket
        // from a different thread (which has platform-dependent semantics).
        timeval timeout{};
        timeout.tv_usec = 100000;

#ifdef _WIN32
        const int ready = select(0, &readSet, nullptr, nullptr, &timeout);
#else
        const int ready = select(sock + 1, &readSet, nullptr, nullptr, &timeout);
#endif
        if (ready == 0) {
            continue;
        }
        if (ready == SOCKET_ERROR) {
            if (!m_running.load()) {
                break;
            }
            continue;
        }

        sockaddr_in clientAddr{};
        socklen_t clientAddrLen = sizeof(clientAddr);
        const int bytesReceived = recvfrom(
            sock,
            reinterpret_cast<char*>(buffer),
            static_cast<int>(sizeof(buffer)),
            0,
            reinterpret_cast<sockaddr*>(&clientAddr),
            &clientAddrLen
        );

        // Reject truncated and oversized datagrams instead of parsing a partial struct.
        if (bytesReceived != static_cast<int>(sizeof(TrackingPacket))) {
            continue;
        }

        TrackingPacket packet{};
        std::memcpy(&packet, buffer, sizeof(packet));

        if (packet.magic == IPPHONE_VR_MAGIC && m_callback) {
            m_callback(packet);
        }
    }

    closesocket(sock);
#ifdef _WIN32
    WSACleanup();
#endif
    m_running.store(false);
}
