// Link against the patched upstream plugin; do not duplicate its behavior.
#include <gazebo/gazebo.hh>
#include <gazebo/physics/physics.hh>
#include <gazebo/msgs/msgs.hh>
#include <boost/asio.hpp>
#include <Eigen/Eigen>
#include <future>
#include <chrono>
#include <iostream>
#include <sstream>
#define private public
#define protected public
#include "gazebo_mavlink_interface.h"
#undef protected
#undef private

int main(int argc, char **argv) {
  if (argc != 2) {
    std::cerr << "usage: gazebo-model-teardown.test <private-world.sdf>" << std::endl;
    return 1;
  }
  gazebo::setupServer();
  auto world = gazebo::loadWorld(argv[1]);
  if (!world || !world->Running()) {
    std::cerr << "private fixture world is not running" << std::endl;
    return 1;
  }
  {
    gazebo::GazeboMavlinkInterface plugin;
    plugin.world_ = world;
    plugin.model_delete_name_ = "selected";
    plugin.model_delete_scoped_name_ = "selected";
    plugin.previous_imu_seq_ = 1;
    plugin.last_imu_message_.set_seq(1);
    auto update = std::async(std::launch::async, [&plugin]() {
      plugin.OnUpdate(gazebo::common::UpdateInfo());
    });
    if (update.wait_for(std::chrono::milliseconds(60)) != std::future_status::timeout) {
      std::cerr << "normal delayed IMU advanced lockstep" << std::endl;
      return 2;
    }
    auto request = boost::make_shared<gazebo::msgs::Request>();
    request->set_request("entity_delete");
    request->set_data("sibling");
    plugin.OnModelDeleteRequest(request);
    request->set_request("entity_info");
    request->set_data("selected");
    plugin.OnModelDeleteRequest(request);
    request->set_request("entity_delete");
    request->set_data(world->Name() + "::selected");
    plugin.OnModelDeleteRequest(request);
    if (update.wait_for(std::chrono::milliseconds(40)) != std::future_status::timeout || plugin.deleting_) {
      std::cerr << "unrelated entity/request cancelled IMU" << std::endl;
      return 3;
    }
    request->set_request("entity_delete");
    request->set_data("selected");
    plugin.OnModelDeleteRequest(request);
    if (update.wait_for(std::chrono::milliseconds(100)) != std::future_status::ready || !plugin.deleting_) {
      std::cerr << "selected deletion did not cancel IMU wait" << std::endl;
      return 4;
    }
    update.get();
  }
  gazebo::shutdown();
  std::cout << "PASS: actual plugin OnUpdate stays locked after 100 ms with delayed IMU; wrong entity/request/world-scoped name preserve wait; engine-valid selected delete cancels within 100 ms" << std::endl;
}
